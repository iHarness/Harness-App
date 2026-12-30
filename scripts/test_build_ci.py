import unittest
from unittest.mock import patch, call
import build_ci as ci


class QueueTests(unittest.TestCase):
    def setUp(self):
        for name in ("time", "dispatch", "cancel", "state"):
            mock = patch.object(ci, name)
            setattr(self, name, mock.start())
            self.addCleanup(mock.stop)
        self.time.monotonic.return_value = 0
        self.time.sleep.side_effect = self.advance
        self.dispatch.side_effect = [101, 102, 103]

    def advance(self, seconds):
        self.time.monotonic.return_value += seconds

    def test_fast_primary(self):
        self.state.side_effect = ["running", "success"]
        self.assertEqual(ci.build("ios", "abc", 60, 240), 101)
        self.dispatch.assert_called_once_with("ios", "macos-26", "abc")
        self.cancel.assert_not_called()

    def test_backup_wins(self):
        self.state.side_effect = ["queued"] * 5 + ["running", "success"]
        self.assertEqual(ci.build("windows", "abc", 60, 240), 102)
        self.assertEqual(self.dispatch.call_args_list, [
            call("windows", "primary", "abc"), call("windows", "backup", "abc")])
        self.assertEqual(self.time.monotonic.return_value, 80)
        self.cancel.assert_called_once_with(101)

    def test_no_retry_on_test_failure_or_user_cancellation(self):
        self.state.side_effect = ["failure", "cancelled"]
        for _ in range(2):
            with self.assertRaises(RuntimeError):
                ci.build("linux", "abc", 60, 240)
        self.assertEqual(self.dispatch.call_count, 2)
        self.cancel.assert_not_called()

    def test_no_machine_assigned(self):
        self.state.side_effect = ["unassigned", "success"]
        self.assertEqual(ci.build("linux", "abc", 60, 240), 102)
        self.cancel.assert_not_called()

    def test_bounded_queue(self):
        self.state.return_value = "queued"
        with self.assertRaises(TimeoutError):
            ci.build("ios", "abc", 60, 240)
        self.assertEqual(self.dispatch.call_count, 3)
        self.assertEqual(self.cancel.call_args_list, [call(101), call(102), call(103)])

    def test_running_job_keeps_its_time(self):
        self.state.side_effect = ["running"] * 15 + ["success"]
        self.assertEqual(ci.build("ios", "abc", 60, 240), 101)
        self.cancel.assert_not_called()


if __name__ == "__main__":
    unittest.main()
