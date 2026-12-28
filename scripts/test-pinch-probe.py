#!/usr/bin/env python3
"""The bisect must never turn an invalid input/precondition into an app regression."""
import pathlib
import copy
import runpy
import unittest

probe = runpy.run_path(str(pathlib.Path(__file__).with_name("pinch-probe")))
classify = probe["classify_report"]
acceptance = probe["acceptance"]


class VerdictTests(unittest.TestCase):
    def test_focused_diagnostics_cannot_masquerade_as_a_complete_matrix(self):
        data = self.five()
        data["selection"] = "fast:2:5"
        data["rows"] = [r for r in data["rows"] if r["mode"] == "fast" and r["start"] == 2 and r["target"] == 5]
        self.assertEqual(classify(data, full=True), "invalid")
        self.assertEqual(classify(data, full=True, focus="fast:2:5"), "good")

    def five(self):
        data = self.sample()
        style = {"crops": True, "minimumColumns": 1, "maximumColumns": 5, "start": 2,
                 "declared": True, "declaredTile": "square", "declaredColumns": [2, 1, 3, 4, 5]}
        data["initial"] = {"style": style, "columns": 2, "savedColumns": None}
        data["source"] = "loopback"
        data["fixture"] = {"declaration": {"tile": "square", "columns": [2, 1, 3, 4, 5]},
                           "requests": {"loginRequests": 34, "thumbnailRequests": 300}}
        template = data["rows"][0]
        data["rows"] = []
        for mode in ["mid", "top", "fast"]:
            for start, target in [(1, 2), (2, 1), (2, 3), (3, 2), (3, 4), (4, 3), (4, 5), (5, 4), (2, 5), (1, 5), (5, 1)]:
                row = copy.deepcopy(template)
                row.update(mode=mode, start=start, target=target, observedColumnsBefore=start, observedColumnsAfter=target)
                row["before"].update(columns=start, maximumColumns=5, style=style)
                row["after"].update(columns=target, rawMaximumScale=max(start / target, 1), rawMinimumScale=min(start / target, 1))
                row["steps"][0].update(observedColumnsBefore=start, observedColumnsAfter=target)
                data["rows"].append(row)
        return data

    def test_five_column_matrix_requires_every_adjacent_and_requested_extreme(self):
        data = self.five()
        self.assertEqual(classify(data, full=True, exit_code=0), "good")
        self.assertEqual(acceptance(data), "passed")
        for start, target in [(3, 4), (4, 3), (4, 5), (5, 4), (2, 5), (5, 1)]:
            incomplete = self.five()
            incomplete["rows"] = [r for r in incomplete["rows"] if (r["start"], r["target"]) != (start, target)]
            self.assertEqual(classify(incomplete, full=True), "invalid")

    def test_fixture_must_resolve_the_actual_declaration_and_fresh_default(self):
        for key, value in [("columns", 1), ("savedColumns", 4)]:
            data = self.five(); data["initial"][key] = value
            self.assertEqual(classify(data, full=True), "invalid")
        data = self.five(); data["initial"]["style"]["declaredColumns"] = [2, 1, 3]
        self.assertEqual(classify(data, full=True), "invalid")
        data = self.five(); data["fixture"]["requests"]["loginRequests"] = 1
        self.assertEqual(classify(data, full=True), "invalid")

    def test_upper_range_no_op_with_qualified_input_is_bad(self):
        for pair in [(3, 4), (4, 5), (5, 4), (4, 3)]:
            data = self.five()
            row = next(r for r in data["rows"] if (r["start"], r["target"]) == pair)
            row["after"]["columns"] = row["observedColumnsAfter"] = row["start"]
            row["steps"][0]["observedColumnsAfter"] = row["start"]
            self.assertEqual(classify(data, full=True), "bad")

    def test_fixture_cannot_pass_a_matrix_for_a_truncated_resolved_range(self):
        data = self.sample()
        data["source"] = "loopback"
        data["initial"]["columns"] = 2
        style = data["initial"]["style"]
        style.update(start=2, declaredTile="square", declaredColumns=[2, 1, 3, 4, 5])
        data["fixture"] = {"declaration": {"tile": "square", "columns": [2, 1, 3, 4, 5]}}
        self.assertEqual(classify(data), "invalid")

    def sample(self):
        style = {"crops": False, "minimumColumns": 1, "maximumColumns": 3, "start": 1, "declared": True}
        rows = []
        for start, target in [(2, 1), (2, 3), (1, 2), (3, 2)]:
            before = {"columns": start, "rawSerial": 4, "minimumColumns": 1, "maximumColumns": 3, "style": style}
            after = {"columns": target, "rawSerial": 5, "peakTouches": 2, "rawStartTouchesInsideViewport": 2,
                     "rawMaximumScale": max(start / target, 1), "rawMinimumScale": min(start / target, 1),
                     "anchorObserved": True, "offsetX": 0, "offsetY": 0,
                     "viewportFrame": [0, 0, 380, 600], "scrollOffsetY": 500, "scrollMinimumY": 0,
                     "scrollMaximumY": 4000, "scrollViewportHeight": 600}
            row = {"mode": "mid", "start": start, "target": target, "before": before, "after": after,
                   "observedColumnsBefore": start, "observedColumnsAfter": target,
                   "tapOpened": True, "singleFingerScrollChanged": True,
                   "xcuiNominalOffsetX": 0, "xcuiNominalOffsetY": 0, "heldMatchesNominalTile": True,
                   "gridBoundsBefore": [0, 380], "gridBoundsAfter": [0, 380],
                   "nominalTileFrameAfter": [100, 100, 180, 180], "inputCentroid": [190, 190]}
            row["steps"] = [{"before": before, "after": after,
                             "observedColumnsBefore": start, "observedColumnsAfter": target}]
            rows.append(row)
        return {"schema": 3, "releasePolicy": "filled", "initial": {"style": style, "columns": 1}, "rows": rows}

    def test_good_requires_rendered_columns_and_two_touches(self):
        self.assertEqual(classify(self.sample()), "good")
        data = self.sample(); data["rows"][0]["after"]["columns"] = 2
        self.assertEqual(classify(data), "bad")
        data = self.sample(); data["rows"][0]["observedColumnsAfter"] = 2
        self.assertEqual(classify(data), "bad")

    def test_one_finger_or_stale_input_is_invalid_not_bad(self):
        for change in [{"peakTouches": 1}, {"rawSerial": 4}]:
            data = self.sample(); data["rows"][0]["after"].update(change)
            self.assertEqual(classify(data), "invalid")

    def test_wrong_initial_state_is_invalid_even_if_final_count_matches(self):
        data = self.sample(); data["rows"][0]["before"]["columns"] = 3
        self.assertEqual(classify(data), "invalid")

    def test_two_touches_without_enough_pinch_travel_are_invalid(self):
        for index, key, value in [(0, "rawMaximumScale", 1.1), (1, "rawMinimumScale", 0.95)]:
            data = self.sample(); data["rows"][index]["after"][key] = value
            self.assertEqual(classify(data), "invalid")

    def test_both_fingers_must_start_inside_the_gallery(self):
        data = self.sample(); data["rows"][0]["after"]["rawStartTouchesInsideViewport"] = 1
        self.assertEqual(classify(data), "invalid")

    def test_a_missing_or_disconnected_step_is_invalid(self):
        data = self.sample(); data["rows"][1]["steps"] = []
        self.assertEqual(classify(data), "invalid")
        data = self.sample(); data["rows"][1]["steps"][0]["before"] = {"columns": 1, "rawSerial": 4}
        self.assertEqual(classify(data), "invalid")

    def test_unsupported_target_is_invalid_not_a_pinch_regression(self):
        data = self.sample(); data["rows"][1]["before"]["maximumColumns"] = 2
        self.assertEqual(classify(data), "invalid")

    def test_a_missing_callback_with_real_input_is_an_app_failure(self):
        data = self.sample(); data["rows"][0]["after"].update(columns=2, callbacks=0)
        data["rows"][0]["observedColumnsAfter"] = 2
        self.assertEqual(classify(data), "bad")

    def test_missing_or_incomplete_data_never_establishes_a_regression(self):
        for data in [{}, {"schema": 1, "rows": []}, self.sample()]:
            self.assertEqual(classify(data, full=True), "invalid")

    def test_unexplained_test_failure_cannot_be_green(self):
        self.assertEqual(classify(self.sample(), exit_code=65), "invalid")

    def test_acceptance_requires_independent_geometry_viewer_and_scroll(self):
        self.assertEqual(acceptance(self.sample()), "passed")
        for field, value in [("xcuiNominalOffsetX", 9), ("xcuiNominalOffsetY", -9),
                             ("tapOpened", False), ("singleFingerScrollChanged", False), ("heldMatchesNominalTile", False)]:
            data = self.sample(); data["rows"][0][field] = value
            self.assertEqual(acceptance(data), "failed")
        data = self.sample(); data["rows"][0]["after"]["offsetY"] = 9
        self.assertEqual(acceptance(data), "failed")

    def test_filled_release_rejects_empty_cells_in_the_first_visible_row(self):
        data = self.sample(); data["rows"][0]["firstRowFilled"] = False
        self.assertEqual(acceptance(data), "failed")

    def test_filled_grid_allows_matching_horizontal_alignment_drift(self):
        data = self.sample(); row = data["rows"][0]
        row["after"]["offsetX"] = row["xcuiNominalOffsetX"] = 70
        self.assertEqual(acceptance(data), "passed")
        row["gridBoundsAfter"] = [70, 450]
        self.assertEqual(acceptance(data), "failed")

    def test_vertical_drift_requires_proven_native_boundary_and_direction(self):
        for offset, edge in [(-50, 0), (50, 4000)]:
            data = self.sample(); row = data["rows"][0]
            row["after"]["offsetY"] = row["xcuiNominalOffsetY"] = offset
            self.assertEqual(acceptance(data), "failed")
            row["after"]["scrollOffsetY"] = edge
            self.assertEqual(acceptance(data), "passed")
            row["after"]["scrollViewportHeight"] = 900
            self.assertEqual(acceptance(data), "failed")
            row["after"]["scrollViewportHeight"] = 600
            row["after"]["offsetY"] = row["xcuiNominalOffsetY"] = -offset
            self.assertEqual(acceptance(data), "failed")

    def test_invisible_or_unexplained_horizontal_anchor_fails(self):
        for frame in [[400, 100, 180, 180], [100, 900, 180, 180]]:
            data = self.sample(); data["rows"][0]["nominalTileFrameAfter"] = frame
            self.assertEqual(acceptance(data), "failed")

    def test_a_pinch_must_not_open_a_viewer(self):
        data = self.sample(); data["rows"][0]["pinchOpenedViewer"] = True
        self.assertEqual(classify(data), "bad")


if __name__ == "__main__":
    unittest.main()
