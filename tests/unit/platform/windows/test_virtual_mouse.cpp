/**
 * @file tests/unit/platform/windows/test_virtual_mouse.cpp
 * @brief Test Zako virtual mouse HID report helpers.
 */

#ifdef _WIN32

  #include <utility>

  #define WIN32_LEAN_AND_MEAN
  #include "../../../tests_common.h"

  #include <src/platform/windows/virtual_mouse.h>
  #include <windows.h>

TEST(VMouseDeviceTests, MovedFromDeviceRejectsOperations) {
  platf::vmouse::device_t source;
  platf::vmouse::device_t destination(std::move(source));

  EXPECT_FALSE(source.is_available());
  EXPECT_FALSE(source.move(1, 1));
  EXPECT_FALSE(source.button(platf::vmouse::BTN_LEFT, false));
  EXPECT_FALSE(source.scroll(1));
  EXPECT_FALSE(source.hscroll(1));
  EXPECT_FALSE(source.send_report(0, 1, 1, 0, 0));
}

TEST(VMouseReportTests, BuildOutputReportSerializesLittleEndianSignedDeltas) {
  const auto report = platf::vmouse::detail::build_output_report(
    platf::vmouse::BTN_LEFT | platf::vmouse::BTN_SIDE,
    0x1234,
    static_cast<int16_t>(-200),
    12,
    static_cast<int8_t>(-7)
  );

  const platf::vmouse::detail::output_report_t expected {
    0x02,
    static_cast<uint8_t>(platf::vmouse::BTN_LEFT | platf::vmouse::BTN_SIDE),
    0x34,
    0x12,
    0x38,
    0xFF,
    0x0C,
    0xF9,
  };

  EXPECT_EQ(report, expected);
}

TEST(VMouseReportTests, FeatureReportBufferMatchesCollectionLength) {
  const auto report = platf::vmouse::detail::build_output_report(
    platf::vmouse::BTN_LEFT,
    1,
    -2,
    3,
    -4
  );
  std::vector<uint8_t> buffer(12, 0xFF);

  ASSERT_TRUE(platf::vmouse::detail::populate_feature_report_buffer(report, buffer));
  EXPECT_EQ(buffer.size(), 12);
  EXPECT_EQ(std::vector<uint8_t>(buffer.begin(), buffer.begin() + 8), std::vector<uint8_t>(report.begin(), report.end()));
  EXPECT_EQ(std::vector<uint8_t>(buffer.begin() + 8, buffer.end()), (std::vector<uint8_t> {0, 0, 0, 0}));

  // A reconnect allocates a fresh zeroed buffer; the same report must be
  // repopulated before the immediate retry.
  buffer.assign(12, 0);
  ASSERT_TRUE(platf::vmouse::detail::populate_feature_report_buffer(report, buffer));
  EXPECT_EQ(std::vector<uint8_t>(buffer.begin(), buffer.begin() + 8), std::vector<uint8_t>(report.begin(), report.end()));

  std::vector<uint8_t> short_buffer(7, 0);
  EXPECT_FALSE(platf::vmouse::detail::populate_feature_report_buffer(report, short_buffer));
}

TEST(VMouseReportTests, ApplyButtonTransitionMaintainsAggregateState) {
  uint8_t buttons = 0;

  buttons = platf::vmouse::detail::apply_button_transition(buttons, platf::vmouse::BTN_LEFT, false);
  EXPECT_EQ(buttons, platf::vmouse::BTN_LEFT);

  buttons = platf::vmouse::detail::apply_button_transition(buttons, platf::vmouse::BTN_RIGHT, false);
  EXPECT_EQ(buttons, platf::vmouse::BTN_LEFT | platf::vmouse::BTN_RIGHT);

  buttons = platf::vmouse::detail::apply_button_transition(buttons, platf::vmouse::BTN_LEFT, true);
  EXPECT_EQ(buttons, platf::vmouse::BTN_RIGHT);
}

TEST(VMouseReportTests, ButtonReleaseUsesTheBackendThatReceivedThePress) {
  // fallback-backend release is required when the original press fell back to libvirtualhid,
  // even if Zako also accepted a later retry.
  EXPECT_TRUE(platf::vmouse::detail::should_fallback_button_release(true, true, true));
  EXPECT_TRUE(platf::vmouse::detail::should_fallback_button_release(true, false, false));

  // A Zako-only press must not produce an unmatched fallback-backend release if its
  // release report fails after the device disconnects.
  EXPECT_FALSE(platf::vmouse::detail::should_fallback_button_release(false, true, false));
  EXPECT_FALSE(platf::vmouse::detail::should_fallback_button_release(false, true, true));

  // Preserve the defensive release for an event with no tracked matching press.
  EXPECT_TRUE(platf::vmouse::detail::should_fallback_button_release(false, false, false));
}

TEST(VMouseReportTests, FallbackButtonStateSurvivesZakoRecoveryUntilRelease) {
  uint8_t fallback_buttons = 0;

  // A press that failed through Zako is injected through libvirtualhid.
  fallback_buttons = platf::vmouse::detail::apply_button_transition(
    fallback_buttons,
    platf::vmouse::BTN_LEFT,
    false
  );
  EXPECT_EQ(fallback_buttons, platf::vmouse::BTN_LEFT);

  // Even if Zako recovers before the release arrives, the fallback path
  // must remember to send the matching release through libvirtualhid.
  const bool release_fallback =
    (fallback_buttons & platf::vmouse::BTN_LEFT) != 0;
  fallback_buttons = platf::vmouse::detail::apply_button_transition(
    fallback_buttons,
    platf::vmouse::BTN_LEFT,
    true
  );

  EXPECT_TRUE(release_fallback);
  EXPECT_EQ(fallback_buttons, 0);
}

TEST(VMouseReportTests, ClearPendingInputStatePreventsStaleReplayAfterReconnect) {
  uint8_t buttons = platf::vmouse::BTN_LEFT | platf::vmouse::BTN_SIDE;
  int64_t pending_dx = 12345;
  int64_t pending_dy = -6789;
  bool dirty = true;

  platf::vmouse::detail::clear_pending_input_state(buttons, pending_dx, pending_dy, dirty);

  EXPECT_EQ(buttons, 0);
  EXPECT_EQ(pending_dx, 0);
  EXPECT_EQ(pending_dy, 0);
  EXPECT_FALSE(dirty);
}

TEST(VMouseReportTests, BuildOutputReportKeepsScrollBytesIndependent) {
  const auto report = platf::vmouse::detail::build_output_report(
    0,
    0,
    0,
    static_cast<int8_t>(-127),
    127
  );

  EXPECT_EQ(report[6], 0x81);
  EXPECT_EQ(report[7], 0x7F);
}

TEST(VMouseReportTests, RelativeDeltaIsSplitWithoutLosingRemainder) {
  int64_t remaining = 70000;
  EXPECT_EQ(platf::vmouse::detail::take_relative_delta(remaining), 32767);
  EXPECT_EQ(remaining, 37233);
  EXPECT_EQ(platf::vmouse::detail::take_relative_delta(remaining), 32767);
  EXPECT_EQ(remaining, 4466);
  EXPECT_EQ(platf::vmouse::detail::take_relative_delta(remaining), 4466);
  EXPECT_EQ(remaining, 0);

  remaining = -70000;
  EXPECT_EQ(platf::vmouse::detail::take_relative_delta(remaining), -32767);
  EXPECT_EQ(remaining, -37233);
  EXPECT_EQ(platf::vmouse::detail::take_relative_delta(remaining), -32767);
  EXPECT_EQ(remaining, -4466);
  EXPECT_EQ(platf::vmouse::detail::take_relative_delta(remaining), -4466);
  EXPECT_EQ(remaining, 0);
}

TEST(VMouseReportTests, RelativeDeltaSplitsAxesIndependently) {
  int64_t x = 40000;
  int64_t y = -12;
  EXPECT_EQ(platf::vmouse::detail::take_relative_delta(x), 32767);
  EXPECT_EQ(platf::vmouse::detail::take_relative_delta(y), -12);
  EXPECT_EQ(x, 7233);
  EXPECT_EQ(y, 0);
}

TEST(VMouseReportTests, FailedBatchDiscardsOnlyItsCapturedRemainder) {
  int64_t pending = 37233;
  pending += 1200;  // A new move arrived while the captured report was in flight.
  platf::vmouse::detail::discard_captured_delta(pending, 37233);
  EXPECT_EQ(pending, 1200);

  pending = -37233 - 900;
  platf::vmouse::detail::discard_captured_delta(pending, -37233);
  EXPECT_EQ(pending, -900);
}

TEST(VMouseReportTests, DisconnectErrorsTriggerImmediateReopen) {
  EXPECT_TRUE(platf::vmouse::detail::should_attempt_immediate_reopen(ERROR_DEVICE_NOT_CONNECTED));
  EXPECT_TRUE(platf::vmouse::detail::should_attempt_immediate_reopen(ERROR_GEN_FAILURE));
  EXPECT_FALSE(platf::vmouse::detail::should_attempt_immediate_reopen(ERROR_INVALID_PARAMETER));
}

#endif
