// HID client integration adapted from Foundation Sunshine (GPL-3.0).
// The Zako Virtual Mouse driver binary remains a separate proprietary component.
/**
 * @file src/platform/windows/virtual_mouse.cpp
 * @brief Zako Virtual Mouse client implementation.
 *
 * Finds and opens the Zako Virtual Mouse HID device by matching
 * VID/PID, then sends mouse data via HID feature reports.
 */
/** @cond INTERNAL */
#define WIN32_LEAN_AND_MEAN
#ifndef WINVER
  #define WINVER 0x0A00
#endif
#ifndef _WIN32_WINNT
  #define _WIN32_WINNT 0x0A00
#endif
#ifndef NOMINMAX
  #define NOMINMAX
#endif
#include <windows.h>

#ifndef CREATE_WAITABLE_TIMER_HIGH_RESOLUTION
  #define CREATE_WAITABLE_TIMER_HIGH_RESOLUTION 0x00000002
#endif

// HID headers
// hidsdi.h defines NTSTATUS and includes hidusage.h before hidpi.h.
// clang-format off
#include <hidsdi.h>
#include <hidpi.h>
// clang-format on
#include "src/logging.h"
#include "src/platform/common.h"
#include "virtual_mouse.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <mutex>
#include <new>
#include <setupapi.h>
#include <thread>
#include <utility>
#include <vector>

// From vmouse_shared.h - duplicated here to avoid driver header dependency
static constexpr uint16_t VMOUSE_VID = 0x1ACE;
static constexpr uint16_t VMOUSE_PID = 0x0002;
static constexpr uint8_t VMOUSE_OUTPUT_REPORT_ID = 0x02;
static constexpr uint16_t VMOUSE_OUTPUT_REPORT_SIZE = 8;

namespace {
#ifdef SUNSHINE_VIRTUAL_MOUSE_STANDALONE_TEST
  struct null_log_t {
    template<typename T>
    null_log_t &
      operator<<(T &&) {
      return *this;
    }
  };

  null_log_t &
    null_log() {
    static null_log_t logger;
    return logger;
  }

  #define VMOUSE_LOG(severity) null_log()
#else
  #define VMOUSE_LOG(severity) BOOST_LOG(severity)
#endif

  /**
   * @brief Convert a wide string to a narrow (UTF-8) string for logging.
   */
  std::string
    wide_to_utf8(const wchar_t *wstr) {
    if (!wstr) {
      return "";
    }
    int len = WideCharToMultiByte(CP_UTF8, 0, wstr, -1, nullptr, 0, nullptr, nullptr);
    if (len <= 0) {
      return "";
    }
    // WideCharToMultiByte writes the terminating NUL when cchWideChar is -1.
    // Allocate the full reported size, then omit that terminator from the result.
    std::string result(static_cast<size_t>(len), '\0');
    if (WideCharToMultiByte(CP_UTF8, 0, wstr, -1, result.data(), len, nullptr, nullptr) <= 0) {
      return {};
    }
    result.resize(static_cast<size_t>(len - 1));
    return result;
  }

  bool
    query_caps(HANDLE device, HIDP_CAPS &caps) {
    PHIDP_PREPARSED_DATA preparsed = nullptr;
    if (!HidD_GetPreparsedData(device, &preparsed)) {
      return false;
    }

    const auto status = HidP_GetCaps(preparsed, &caps);
    HidD_FreePreparsedData(preparsed);
    return status == HIDP_STATUS_SUCCESS;
  }

  bool
    is_vmouse_device(const HIDD_ATTRIBUTES &attrs, const HIDP_CAPS &caps) {
    // The report payload is eight bytes, but HIDP_CAPS reports the largest
    // feature-report size in the top-level collection. Larger collections are
    // valid: the send path pads the buffer to FeatureReportByteLength.
    return attrs.VendorID == VMOUSE_VID &&
           attrs.ProductID == VMOUSE_PID &&
           caps.FeatureReportByteLength >= VMOUSE_OUTPUT_REPORT_SIZE;
  }
}  // namespace

using namespace std::literals;

namespace platf {
  namespace vmouse {
    namespace detail {
      output_report_t
        build_output_report(uint8_t buttons, int16_t delta_x, int16_t delta_y, int8_t scroll_v, int8_t scroll_h) {
        return output_report_t {
          VMOUSE_OUTPUT_REPORT_ID,
          buttons,
          static_cast<uint8_t>(delta_x & 0xFF),
          static_cast<uint8_t>((delta_x >> 8) & 0xFF),
          static_cast<uint8_t>(delta_y & 0xFF),
          static_cast<uint8_t>((delta_y >> 8) & 0xFF),
          static_cast<uint8_t>(scroll_v),
          static_cast<uint8_t>(scroll_h),
        };
      }

      bool
        populate_feature_report_buffer(
          const output_report_t &report,
          std::vector<uint8_t> &buffer
        ) {
        if (buffer.size() < report.size()) {
          return false;
        }
        std::fill(buffer.begin(), buffer.end(), 0);
        std::copy(report.begin(), report.end(), buffer.begin());
        return true;
      }

      uint8_t
        apply_button_transition(uint8_t current_buttons, uint8_t button_mask, bool release) {
        return release ? static_cast<uint8_t>(current_buttons & ~button_mask) :
                         static_cast<uint8_t>(current_buttons | button_mask);
      }

      bool
        should_fallback_button_release(
          bool fallback_was_pressed,
          bool zako_was_pressed,
          bool zako_release_sent
        ) {
        // The fallback backend must receive a release only if it received the matching
        // press, or if neither backend owns that press and a defensive release
        // is needed to clear an otherwise untracked state.
        return fallback_was_pressed || (!zako_was_pressed && !zako_release_sent);
      }

      bool
        should_attempt_immediate_reopen(unsigned long err) {
        return err == ERROR_DEVICE_NOT_CONNECTED || err == ERROR_GEN_FAILURE;
      }

      int16_t
        take_relative_delta(int64_t &remaining) {
        const auto chunk = std::clamp<int64_t>(remaining, -32767, 32767);
        remaining -= chunk;
        return static_cast<int16_t>(chunk);
      }

      void
        discard_captured_delta(int64_t &accumulated, int64_t captured) {
        accumulated -= captured;
      }

      void
        clear_pending_input_state(uint8_t &buttons, int64_t &accum_dx, int64_t &accum_dy, bool &accum_dirty) {
        buttons = 0;
        accum_dx = 0;
        accum_dy = 0;
        accum_dirty = false;
      }
    }  // namespace detail

    // ========================================================================
    // Implementation Detail
    // ========================================================================

    // Flush interval for accumulated mouse movement.
    // Combined with deadline-based scheduling, 2ms is enough to push toward
    // the current UMDF/HID path limit without adding an extra sleep after each
    // HidD_SetFeature() call.
    static constexpr auto FLUSH_INTERVAL = std::chrono::milliseconds(2);

    struct device_t::impl_t {
      HANDLE hDevice = INVALID_HANDLE_VALUE;
      std::vector<uint8_t> feature_report_buffer;
      std::atomic<bool> device_available {false};

      // Shared state for accumulated mouse deltas and current button state.
      std::mutex state_mutex;
      std::condition_variable wake_cv;
      uint8_t buttonState = 0;
      int64_t accum_dx = 0;
      int64_t accum_dy = 0;
      bool accum_dirty = false;
      std::atomic<bool> stop_requested {false};

      // Serialize movement-batch extraction and HID writes so the flush
      // thread and synchronous button/scroll paths cannot consume the same
      // pending movement or race each other's reports.
      std::mutex send_mutex;

      // Throttle reopen attempts after the device disconnects (e.g. driver
      // re-enumeration via `pnputil /remove-device` + `devcon install`).
      // Without this, input would remain on Sunshine's fallback mouse backend
      // until the host service is restarted manually.
      std::chrono::steady_clock::time_point last_reopen_attempt {};
      static constexpr auto REOPEN_RETRY_INTERVAL = std::chrono::seconds(2);

      // Flush thread and high-resolution waitable timer.
      std::thread flush_thread;
      HANDLE flush_timer = nullptr;

      impl_t() {
        flush_timer = CreateWaitableTimerExW(nullptr, nullptr, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, TIMER_ALL_ACCESS);
        if (!flush_timer) {
          flush_timer = CreateWaitableTimerExW(nullptr, nullptr, 0, TIMER_ALL_ACCESS);
        }
      }

      ~impl_t() {
        stop_flush_thread();
        close();
        if (flush_timer) {
          CloseHandle(flush_timer);
        }
      }

      void sleep_for(const std::chrono::nanoseconds &duration) {
        if (!flush_timer || duration.count() <= 0) {
          std::this_thread::sleep_for(duration);
          return;
        }
        LARGE_INTEGER due_time {};
        due_time.QuadPart = duration.count() / -100;
        if (due_time.QuadPart == 0) {
          due_time.QuadPart = -1;
        }
        if (SetWaitableTimer(flush_timer, &due_time, 0, nullptr, nullptr, FALSE)) {
          WaitForSingleObject(flush_timer, INFINITE);
        } else {
          std::this_thread::sleep_for(duration);
        }
      }

      void
        stop_flush_thread() {
        stop_requested.store(true, std::memory_order_release);
        wake_cv.notify_one();
        if (flush_thread.joinable()) {
          flush_thread.join();
        }
      }

      void
        start_flush_thread() {
        // Guard: if a flush thread is already running (typical for the
        // reopen-from-flush-thread path), do nothing. Replacing the
        // std::thread object while the old one is joinable would call
        // std::terminate() and crash the process.
        if (flush_thread.joinable()) {
          return;
        }
        stop_requested.store(false, std::memory_order_release);
        flush_thread = std::thread([this]() {
          SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_HIGHEST);

          bool active = false;
          auto next_deadline = std::chrono::steady_clock::time_point {};

          while (!stop_requested.load(std::memory_order_acquire)) {
            if (!active) {
              std::unique_lock<std::mutex> lk(state_mutex);
              // Wait with timeout so we can periodically poll for device
              // re-arrival even when there is no pending input. Without this,
              // an unplug/reinstall while the client has no input activity
              // would leave the handle closed forever.
              wake_cv.wait_for(lk, REOPEN_RETRY_INTERVAL, [this]() {
                return stop_requested.load(std::memory_order_acquire) || accum_dirty;
              });

              if (stop_requested.load(std::memory_order_acquire)) {
                break;
              }

              // Periodic re-acquire / liveness path: if device handle is closed,
              // try to reopen even without input. If handle is open, query
              // preparsed data as a read-only liveness ping so we can detect
              // a silent driver removal and close the stale handle.
              // Throttled by REOPEN_RETRY_INTERVAL.
              //
              // Drop state_mutex before taking send_mutex. The combined
              // lock order is send_mutex -> state_mutex; move() only takes
              // state_mutex and never waits for send_mutex. Keeping this path
              // unlocked before send_mutex avoids a lock-order cycle.
              if (!accum_dirty) {
                lk.unlock();
                std::lock_guard<std::mutex> send_lk(send_mutex);
                {
                  // move() only takes state_mutex. Recheck while holding it so a
                  // newly queued delta is never discarded by a concurrent liveness probe.
                  std::unique_lock<std::mutex> state_lk(state_mutex);
                  if (accum_dirty) {
                    continue;
                  }

                  const auto now = std::chrono::steady_clock::now();
                  if (now - last_reopen_attempt >= REOPEN_RETRY_INTERVAL) {
                    last_reopen_attempt = now;
                    if (hDevice == INVALID_HANDLE_VALUE) {
                      // Do not block move() while SetupDi enumerates devices; unavailable
                      // input must reach the existing fallback path immediately.
                      state_lk.unlock();
                      if (open()) {
                        VMOUSE_LOG(info) << "vmouse: Re-acquired virtual mouse device after disconnect (proactive)"sv;
                      }
                    } else {
                      PHIDP_PREPARSED_DATA pp = nullptr;
                      if (!HidD_GetPreparsedData(hDevice, &pp)) {
                        // The device disappeared without an input report failing.
                        // Clear its held-button snapshot before a later reconnect so
                        // stale presses cannot be replayed to the re-enumerated device.
                        VMOUSE_LOG(warning) << "vmouse: Liveness ping failed, closing stale handle"sv;
                        close();
                        detail::clear_pending_input_state(buttonState, accum_dx, accum_dy, accum_dirty);
                        last_reopen_attempt = {};
                      } else {
                        HidD_FreePreparsedData(pp);
                      }
                    }
                  }
                }
                continue;
              }

              active = true;
              next_deadline = std::chrono::steady_clock::now() + FLUSH_INTERVAL;
            }

            const auto now = std::chrono::steady_clock::now();
            if (next_deadline > now) {
              const auto sleep_period = next_deadline - now;
              sleep_for(sleep_period);
            }

            if (stop_requested.load(std::memory_order_acquire)) {
              break;
            }

            flush_accumulated();
            next_deadline += FLUSH_INTERVAL;

            // Catch-up clamp: if HidD_SetFeature stalled (it can take >2ms,
            // and the send_mutex may also block on a synchronous button() /
            // scroll() call), next_deadline can fall arbitrarily far behind
            // wall clock, which would otherwise cause an unbounded burst of
            // back-to-back reports once the stall clears. Clamp the deadline
            // to one interval ahead of now so we resync with the wall clock
            // and pace at FLUSH_INTERVAL again.
            const auto after_send = std::chrono::steady_clock::now();
            if (next_deadline + FLUSH_INTERVAL < after_send) {
              next_deadline = after_send + FLUSH_INTERVAL;
            }

            std::lock_guard<std::mutex> lk(state_mutex);
            active = accum_dirty;
          }
        });
      }

      bool
        take_accumulated_report(
          uint8_t &buttons,
          int16_t &dx,
          int16_t &dy,
          int64_t &pending_dx,
          int64_t &pending_dy
        ) {
        std::lock_guard<std::mutex> lk(state_mutex);
        if (!accum_dirty) {
          return false;
        }

        buttons = buttonState;
        dx = detail::take_relative_delta(accum_dx);
        dy = detail::take_relative_delta(accum_dy);
        // Snapshot the remainder belonging to this batch. The send lock keeps
        // another consumer from taking it while the report is in flight.
        pending_dx = accum_dx;
        pending_dy = accum_dy;
        accum_dirty = accum_dx != 0 || accum_dy != 0;
        return true;
      }

      bool
        flush_accumulated() {
        // Serialize extraction and transmission. New move() calls may still
        // append while the report is in flight, but no other sender can consume
        // the captured remainder before a failed batch is discarded.
        std::lock_guard<std::mutex> send_lk(send_mutex);
        uint8_t buttons;
        int16_t dx;
        int16_t dy;
        int64_t pending_dx = 0;
        int64_t pending_dy = 0;
        if (!take_accumulated_report(buttons, dx, dy, pending_dx, pending_dy)) {
          return false;
        }

        if (sendReportDirectLocked(buttons, dx, dy, 0, 0)) {
          return true;
        }

        // Drop only the remainder captured with this failed report. Preserve
        // movement appended concurrently while HidD_SetFeature was in flight.
        std::lock_guard<std::mutex> lk(state_mutex);
        detail::discard_captured_delta(accum_dx, pending_dx);
        detail::discard_captured_delta(accum_dy, pending_dy);
        accum_dirty = accum_dx != 0 || accum_dy != 0;
        return false;
      }

      void
        close() {
        device_available.store(false, std::memory_order_release);
        if (hDevice != INVALID_HANDLE_VALUE) {
          CloseHandle(hDevice);
          hDevice = INVALID_HANDLE_VALUE;
        }
        feature_report_buffer.clear();
      }

      /**
       * @brief Find and open the virtual mouse HID device.
       *
       * Enumerates all HID devices and finds the one matching our VID/PID.
       * Opens it for writing (to send output reports).
       */
      bool
        open() {
        GUID hidGuid;
        HidD_GetHidGuid(&hidGuid);

        HDEVINFO devInfoSet = SetupDiGetClassDevsW(
          &hidGuid,
          NULL,
          NULL,
          DIGCF_PRESENT | DIGCF_DEVICEINTERFACE
        );

        if (devInfoSet == INVALID_HANDLE_VALUE) {
          VMOUSE_LOG(debug) << "vmouse: SetupDiGetClassDevs failed"sv;
          return false;
        }

        bool found = false;
        SP_DEVICE_INTERFACE_DATA devInterfaceData;
        devInterfaceData.cbSize = sizeof(SP_DEVICE_INTERFACE_DATA);

        for (DWORD i = 0;
             SetupDiEnumDeviceInterfaces(devInfoSet, NULL, &hidGuid, i, &devInterfaceData);
             i++) {
          // Get required buffer size
          DWORD requiredSize = 0;
          SetupDiGetDeviceInterfaceDetailW(devInfoSet, &devInterfaceData, NULL, 0, &requiredSize, NULL);
          if (requiredSize == 0) {
            continue;
          }

          // Allocate and get detail
          auto detailBuf = std::make_unique<BYTE[]>(requiredSize);
          auto *detail = reinterpret_cast<PSP_DEVICE_INTERFACE_DETAIL_DATA_W>(detailBuf.get());
          detail->cbSize = sizeof(SP_DEVICE_INTERFACE_DETAIL_DATA_W);

          if (!SetupDiGetDeviceInterfaceDetailW(
                devInfoSet,
                &devInterfaceData,
                detail,
                requiredSize,
                NULL,
                NULL
              )) {
            continue;
          }

          // Open with no access first so we can inspect attributes even if
          // the device only allows write access for output reports.
          HANDLE h = CreateFileW(
            detail->DevicePath,
            0,
            FILE_SHARE_READ | FILE_SHARE_WRITE,
            NULL,
            OPEN_EXISTING,
            0,
            NULL
          );

          if (h == INVALID_HANDLE_VALUE) {
            continue;
          }

          // Check if this is our virtual mouse device.
          HIDD_ATTRIBUTES attrs;
          attrs.Size = sizeof(HIDD_ATTRIBUTES);
          if (HidD_GetAttributes(h, &attrs)) {
            HIDP_CAPS caps;
            if (query_caps(h, caps) && is_vmouse_device(attrs, caps)) {
              // The first handle is intentionally opened with zero access so
              // we can inspect HID attributes without requiring write access.
              // HidD_SetFeature requires a writable handle, so acquire a
              // second handle with GENERIC_WRITE before adopting the device.
              HANDLE write_handle = CreateFileW(
                detail->DevicePath,
                GENERIC_WRITE,
                FILE_SHARE_READ | FILE_SHARE_WRITE,
                NULL,
                OPEN_EXISTING,
                0,
                NULL
              );

              if (write_handle != INVALID_HANDLE_VALUE) {
                // Allocate the report buffer before adopting the writable HID
                // handle. Keep the inspection handle for the common cleanup
                // below; only the writable handle becomes hDevice.
                std::vector<uint8_t> report_buffer;
                try {
                  report_buffer.assign(caps.FeatureReportByteLength, 0);
                } catch (const std::bad_alloc &) {
                  VMOUSE_LOG(error) << "vmouse: Could not allocate HID feature report buffer"sv;
                  CloseHandle(write_handle);
                  CloseHandle(h);
                  continue;
                }

                hDevice = write_handle;
                feature_report_buffer = std::move(report_buffer);
                found = true;

                VMOUSE_LOG(info) << "vmouse: Found virtual mouse device at "sv
                                 << wide_to_utf8(detail->DevicePath);
                // The inspection handle is closed by the common cleanup
                // immediately after this candidate block.
              }
            }
          }

          CloseHandle(h);

          // One matching virtual mouse is sufficient. Stop enumerating after
          // adopting it so duplicate HID interfaces cannot replace the active
          // writable handle and leak the previously opened one.
          if (found) {
            break;
          }
        }

        SetupDiDestroyDeviceInfoList(devInfoSet);

        if (!found) {
          VMOUSE_LOG(debug) << "vmouse: Virtual mouse device not found (VID="sv
                            << std::hex << VMOUSE_VID
                            << " PID="sv << VMOUSE_PID << ")"sv;
        }

        device_available.store(found, std::memory_order_release);
        if (found) {
          start_flush_thread();
        }

        return found;
      }

      /**
       * @brief Directly send an output report to the virtual mouse driver.
       * Called from the flush thread or for non-movement reports.
       */
      bool
        sendReportDirect(uint8_t buttons, int16_t dx, int16_t dy, int8_t sv, int8_t sh) {
        if (!device_available.load(std::memory_order_acquire)) {
          return false;
        }
        std::lock_guard<std::mutex> send_lk(send_mutex);
        if (!device_available.load(std::memory_order_acquire)) {
          return false;
        }
        return sendReportDirectLocked(buttons, dx, dy, sv, sh);
      }

      bool
        sendReportDirectLocked(uint8_t buttons, int16_t dx, int16_t dy, int8_t sv, int8_t sh) {
        const auto clear_button_state = [this]() {
          std::lock_guard<std::mutex> state_lk(state_mutex);
          buttonState = 0;
        };

        // A movement flush may have captured an older button snapshot before a
        // concurrent press/release. Refresh the state at the serialized send
        // point so an older queued report cannot undo a newer button event.
        {
          std::lock_guard<std::mutex> state_lk(state_mutex);
          buttons = buttonState;
        }

        // If the handle was closed (device disconnected, driver reinstalled),
        // try to re-open at most once every REOPEN_RETRY_INTERVAL so a
        // back-to-back stream of input events doesn't enumerate HID devices on
        // every call.
        if (hDevice == INVALID_HANDLE_VALUE) {
          const auto now = std::chrono::steady_clock::now();
          if (now - last_reopen_attempt >= REOPEN_RETRY_INTERVAL) {
            last_reopen_attempt = now;
            if (open()) {
              VMOUSE_LOG(info) << "vmouse: Re-acquired virtual mouse device after disconnect"sv;
            }
          }
          if (hDevice == INVALID_HANDLE_VALUE) {
            clear_button_state();
            return false;
          }
        }

        const auto report = detail::build_output_report(buttons, dx, dy, sv, sh);
        if (!detail::populate_feature_report_buffer(report, feature_report_buffer)) {
          VMOUSE_LOG(error) << "vmouse: Feature report buffer is smaller than the Zako report"sv;
          close();
          clear_button_state();
          return false;
        }

        BOOL result = HidD_SetFeature(
          hDevice,
          static_cast<PVOID>(feature_report_buffer.data()),
          static_cast<ULONG>(feature_report_buffer.size())
        );

        if (!result) {
          const DWORD err = GetLastError();
          // A failed report means this HID path is not currently usable, even
          // when Windows reports an error other than DEVICE_NOT_CONNECTED or
          // GEN_FAILURE. Mark it unavailable so the caller uses Sunshine's
          // existing mouse backend instead of silently queueing movement that cannot flush.
          close();
          last_reopen_attempt = std::chrono::steady_clock::now();

          // For known disconnect errors, try one immediate re-enumeration. For
          // other errors, wait for the normal throttled recovery path.
          if (detail::should_attempt_immediate_reopen(err) && open()) {
            VMOUSE_LOG(info) << "vmouse: Re-acquired virtual mouse device after disconnect (immediate)"sv;
            // open() allocates a fresh, zeroed buffer. Rebuild the original
            // report before the immediate retry; otherwise the retry would send
            // an all-zero report and incorrectly report success.
            if (detail::populate_feature_report_buffer(report, feature_report_buffer) && HidD_SetFeature(hDevice, static_cast<PVOID>(feature_report_buffer.data()), static_cast<ULONG>(feature_report_buffer.size()))) {
              return true;
            }
            // The reopened handle also failed. Close it so callers reliably
            // observe the unavailable state and use the fallback input path.
            close();
            last_reopen_attempt = std::chrono::steady_clock::now();
          }
          // Neither the original nor reopened device accepted this report.
          // Never replay its button snapshot after a later reconnect.
          clear_button_state();
          return false;
        }

        return true;
      }
    };

    // ========================================================================
    // device_t Methods
    // ========================================================================

    device_t::device_t():
        impl(std::make_unique<impl_t>()) {}

    device_t::~device_t() = default;
    device_t::device_t(device_t &&other) noexcept = default;
    device_t &
      device_t::operator=(device_t &&other) noexcept = default;

    bool
      device_t::is_available() const {
      return impl && impl->device_available.load(std::memory_order_acquire);
    }

    bool
      device_t::move(int32_t delta_x, int32_t delta_y) {
      if (!impl || !impl->device_available.load(std::memory_order_acquire)) {
        return false;
      }

      // Only queue movement while the HID device is known to be available.
      // If it disconnects before the flush, flush_accumulated() drops the
      // failed batch instead of replaying stale relative movement on reconnect.
      bool should_notify = false;
      {
        std::lock_guard<std::mutex> lk(impl->state_mutex);
        // Recheck after acquiring the lock. A disconnect may have happened
        // after the fast-path check above but before this critical section.
        // In that case, let the caller use Sunshine's fallback backend instead of queueing
        // movement that could be replayed after the HID device reconnects.
        if (!impl->device_available.load(std::memory_order_acquire)) {
          return false;
        }

        should_notify = !impl->accum_dirty;
        impl->accum_dx += delta_x;
        impl->accum_dy += delta_y;
        impl->accum_dirty = true;
      }

      if (should_notify) {
        impl->wake_cv.notify_one();
      }

      return true;
    }

    bool
      device_t::button(uint8_t button_mask, bool release) {
      if (!impl || !impl->device_available.load(std::memory_order_acquire)) {
        return false;
      }

      // Avoid waiting behind reconnect enumeration when the device is already
      // known unavailable; Sunshine can route this event through its fallback.
      std::lock_guard<std::mutex> send_lk(impl->send_mutex);
      if (!impl->device_available.load(std::memory_order_acquire)) {
        return false;
      }

      // Keep extraction and transmission serialized with the flush worker so
      // a failed report can discard only its own pending remainder.
      uint8_t buttons;
      bool should_notify = false;
      int16_t dx = 0;
      int16_t dy = 0;
      int64_t pending_dx = 0;
      int64_t pending_dy = 0;

      {
        std::lock_guard<std::mutex> lk(impl->state_mutex);
        impl->buttonState = detail::apply_button_transition(impl->buttonState, button_mask, release);
        buttons = impl->buttonState;

        if (impl->accum_dirty) {
          dx = detail::take_relative_delta(impl->accum_dx);
          dy = detail::take_relative_delta(impl->accum_dy);
          pending_dx = impl->accum_dx;
          pending_dy = impl->accum_dy;
          impl->accum_dirty = impl->accum_dx != 0 || impl->accum_dy != 0;
          should_notify = impl->accum_dirty;
        }
      }

      // Single combined report: a HID mouse input report carries buttons +
      // movement together, so we don't need a separate button-only follow-up.
      // On failure, discard only the captured remainder and preserve any new
      // movement queued while the HID write was in flight.
      const bool sent = impl->sendReportDirectLocked(buttons, dx, dy, 0, 0);
      if (!sent) {
        std::lock_guard<std::mutex> lk(impl->state_mutex);

        // A failed button report means the device did not accept this state.
        // Clear it before a later reconnect so a press that was routed through
        // A fallback-routed press cannot be replayed as a stale
        // Zako button-down on the next movement report.
        impl->buttonState = 0;

        if (pending_dx != 0 || pending_dy != 0) {
          detail::discard_captured_delta(impl->accum_dx, pending_dx);
          detail::discard_captured_delta(impl->accum_dy, pending_dy);
          impl->accum_dirty = impl->accum_dx != 0 || impl->accum_dy != 0;
          should_notify = impl->accum_dirty;
        }
      }
      if (should_notify) {
        impl->wake_cv.notify_one();
      }
      return sent;
    }

    bool
      device_t::scroll(int8_t distance) {
      if (!impl || !impl->device_available.load(std::memory_order_acquire)) {
        return false;
      }

      uint8_t buttons;
      {
        std::lock_guard<std::mutex> lk(impl->state_mutex);
        buttons = impl->buttonState;
      }
      return impl->sendReportDirect(buttons, 0, 0, distance, 0);
    }

    bool
      device_t::hscroll(int8_t distance) {
      if (!impl || !impl->device_available.load(std::memory_order_acquire)) {
        return false;
      }

      uint8_t buttons;
      {
        std::lock_guard<std::mutex> lk(impl->state_mutex);
        buttons = impl->buttonState;
      }
      return impl->sendReportDirect(buttons, 0, 0, 0, distance);
    }

    bool
      device_t::send_report(uint8_t buttons, int16_t delta_x, int16_t delta_y, int8_t scroll_v, int8_t scroll_h) {
      if (!impl || !impl->device_available.load(std::memory_order_acquire)) {
        return false;
      }

      {
        std::lock_guard<std::mutex> lk(impl->state_mutex);
        impl->buttonState = buttons;
      }
      return impl->sendReportDirect(buttons, delta_x, delta_y, scroll_v, scroll_h);
    }

    // ========================================================================
    // Factory Functions
    // ========================================================================

    device_t
      create() {
      device_t dev;
      if (!dev.impl->open()) {
        VMOUSE_LOG(info) << "vmouse: Virtual mouse driver not available, "
                            "falling back to Sunshine's existing mouse backend; background detection remains active"sv;
        // Keep the flush/reconnect worker alive so a driver installed while Sunshine
        // is running can be detected without restarting the host.
        dev.impl->start_flush_thread();
      }
      return dev;
    }

    bool
      is_driver_installed() {
      GUID hidGuid;
      HidD_GetHidGuid(&hidGuid);

      HDEVINFO devInfoSet = SetupDiGetClassDevsW(
        &hidGuid,
        NULL,
        NULL,
        DIGCF_PRESENT | DIGCF_DEVICEINTERFACE
      );

      if (devInfoSet == INVALID_HANDLE_VALUE) {
        return false;
      }

      bool found = false;
      SP_DEVICE_INTERFACE_DATA devInterfaceData;
      devInterfaceData.cbSize = sizeof(SP_DEVICE_INTERFACE_DATA);

      for (DWORD i = 0;
           SetupDiEnumDeviceInterfaces(devInfoSet, NULL, &hidGuid, i, &devInterfaceData);
           i++) {
        DWORD requiredSize = 0;
        SetupDiGetDeviceInterfaceDetailW(devInfoSet, &devInterfaceData, NULL, 0, &requiredSize, NULL);
        if (requiredSize == 0) {
          continue;
        }

        auto detailBuf = std::make_unique<BYTE[]>(requiredSize);
        auto *detail = reinterpret_cast<PSP_DEVICE_INTERFACE_DETAIL_DATA_W>(detailBuf.get());
        detail->cbSize = sizeof(SP_DEVICE_INTERFACE_DETAIL_DATA_W);

        if (!SetupDiGetDeviceInterfaceDetailW(
              devInfoSet,
              &devInterfaceData,
              detail,
              requiredSize,
              NULL,
              NULL
            )) {
          continue;
        }

        HANDLE h = CreateFileW(
          detail->DevicePath,
          0,  // No access needed, just check attributes
          FILE_SHARE_READ | FILE_SHARE_WRITE,
          NULL,
          OPEN_EXISTING,
          0,
          NULL
        );

        if (h == INVALID_HANDLE_VALUE) {
          continue;
        }

        HIDD_ATTRIBUTES attrs;
        attrs.Size = sizeof(HIDD_ATTRIBUTES);
        if (HidD_GetAttributes(h, &attrs)) {
          HIDP_CAPS caps;
          if (query_caps(h, caps) && is_vmouse_device(attrs, caps)) {
            found = true;
            CloseHandle(h);
            break;
          }
        }

        CloseHandle(h);
      }

      SetupDiDestroyDeviceInfoList(devInfoSet);
      return found;
    }

  }  // namespace vmouse
}  // namespace platf

#undef VMOUSE_LOG
/** @endcond */
