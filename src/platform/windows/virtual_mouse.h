/**
 * @file src/platform/windows/virtual_mouse.h
 * @brief Zako Virtual Mouse client interface.
 *
 * Communicates with the UMDF virtual mouse driver via standard HID feature reports.
 * When the driver is not available, operations fail cleanly so Sunshine can
 * route input through its existing virtual mouse backend.
 */
// Client interface adapted from Apollo's GPL-3.0 Zako integration; see third_party/notices/ZakoVirtualMouse.md.
#pragma once

#include <array>
#include <cstdint>
#include <memory>
#include <string>
#include <vector>

namespace platf {
  namespace vmouse {

    // Button flags (same as VMOUSE_BUTTON_* in vmouse_shared.h).
    // Named BTN_* to avoid collision with Windows BUTTON_LEFT/MIDDLE/RIGHT macros.
    /** @brief Bit flag for the left mouse button. */
    constexpr uint8_t BTN_LEFT = 0x01;
    /** @brief Bit flag for the right mouse button. */
    constexpr uint8_t BTN_RIGHT = 0x02;
    /** @brief Bit flag for the middle mouse button. */
    constexpr uint8_t BTN_MIDDLE = 0x04;
    /** @brief Bit flag for the X1 (back) mouse button. */
    constexpr uint8_t BTN_SIDE = 0x08;
    /** @brief Bit flag for the X2 (forward) mouse button. */
    constexpr uint8_t BTN_EXTRA = 0x10;

    /** @cond INTERNAL */
    namespace detail {
      using output_report_t = std::array<uint8_t, 8>;

      output_report_t
        build_output_report(uint8_t buttons, int16_t delta_x, int16_t delta_y, int8_t scroll_v, int8_t scroll_h);

      bool
        populate_feature_report_buffer(
          const output_report_t &report,
          std::vector<uint8_t> &buffer
        );

      uint8_t
        apply_button_transition(uint8_t current_buttons, uint8_t button_mask, bool release);

      bool
        should_fallback_button_release(
          bool fallback_was_pressed,
          bool zako_was_pressed,
          bool zako_release_sent
        );

      bool
        should_attempt_immediate_reopen(unsigned long err);

      int16_t
        take_relative_delta(int64_t &remaining);

      void
        discard_captured_delta(int64_t &accumulated, int64_t captured);
      void
        clear_pending_input_state(uint8_t &buttons, int64_t &accum_dx, int64_t &accum_dy, bool &accum_dirty);
    }  // namespace detail

    /** @endcond */

    /**
     * @brief Virtual mouse device handle.
     *
     * Manages the HID device connection and provides methods for sending
     * mouse input through the UMDF virtual mouse driver.
     */
    class device_t {
    public:
      /** @brief Construct an empty virtual mouse device handle. */
      device_t();
      /** @brief Stop the worker thread and release the HID device handle. */
      ~device_t();

      // Non-copyable
      device_t(const device_t &) = delete;
      device_t &operator=(const device_t &) = delete;

      // Movable
      /**
       * @brief Transfer ownership of another virtual mouse device handle.
       * @param other Source handle.
       */
      device_t(device_t &&other) noexcept;
      /**
       * @brief Replace this handle with another handle's state.
       * @param other Source handle.
       * @return Reference to this handle.
       */
      device_t &operator=(device_t &&other) noexcept;

      /**
       * @brief Check if the virtual mouse driver is connected.
       * @return true if the HID device is open and ready.
       */
      bool
        is_available() const;

      /**
       * @brief Send a relative mouse movement.
       * @param delta_x X movement
       * @param delta_y Y movement
       * @return true on success.
       */
      bool
        move(int32_t delta_x, int32_t delta_y);

      /**
       * @brief Press or release a mouse button.
       * @param button_mask BTN_* flags for the button.
       * @param release true to release, false to press.
       * @return true on success.
       */
      bool
        button(uint8_t button_mask, bool release);

      /**
       * @brief Send vertical scroll.
       * @param distance Scroll distance (-127 to 127, positive = up).
       * @return true on success.
       */
      bool
        scroll(int8_t distance);

      /**
       * @brief Send horizontal scroll.
       * @param distance Scroll distance (-127 to 127, positive = right).
       * @return true on success.
       */
      bool
        hscroll(int8_t distance);

      /**
       * @brief Send a combined mouse report (movement + buttons + scroll).
       *
       * More efficient than calling move/button/scroll separately when
       * multiple changes happen simultaneously.
       *
       * @param buttons Current button state (BTN_* flags OR'd together)
       * @param delta_x X movement
       * @param delta_y Y movement
       * @param scroll_v Vertical scroll
       * @param scroll_h Horizontal scroll
       * @return true on success.
       */
      bool
        send_report(uint8_t buttons, int16_t delta_x, int16_t delta_y, int8_t scroll_v, int8_t scroll_h);

    private:
      /** @cond INTERNAL */
      struct impl_t;
      std::unique_ptr<impl_t> impl;
      /** @endcond */

      friend device_t create();
    };

    /**
     * @brief Try to create and connect to the virtual mouse driver.
     * @return A device_t instance. Check is_available() to see if connection succeeded.
     */
    device_t
      create();

    /**
     * @brief Check if the virtual mouse driver is installed on the system.
     * @return true if the driver device is found.
     */
    bool
      is_driver_installed();

  }  // namespace vmouse
}  // namespace platf
