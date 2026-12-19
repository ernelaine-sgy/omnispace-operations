# Phase 1 screens (2026-12-19)

Rendered from the real React components with sample data (no live data), in a headless renderer, at 960 px wide.
The renderer lays out buttons and some grid gaps a little differently from a browser; the content, order and
charts are what the app draws. Checked by eye: insight list and detail with the profit bridge, actions list and
detail with the measured result, profit bridge with the category breakdown, drill-through table, KPI Dictionary.
Fixes made from this review: waterfall axis starts above zero when the steps are small (labelled on the chart),
peso sign in insight text, action detail layout, drill-through table no longer breaks order numbers.
