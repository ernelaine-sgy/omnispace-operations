"use client";

// The reporting period a screen shows: the option picked (lib/periods.js PERIOD_OPTIONS), what was picked with it
// (a day, a month, a year or two dates) and the bounds they give. Every dashboard uses this, so every screen offers
// the same periods.

import { useMemo, useState } from "react";
import { periodBounds } from "../lib/periods.js";
import { addDays } from "../lib/olap.js";

export function usePeriod(today, initial = "30d") {
  const [rangeKey, setRangeKey] = useState(initial);
  const [pick, setPick] = useState(() => {
    const yesterday = addDays(today, -1);
    return { day: yesterday, month: yesterday.slice(0, 7), year: yesterday.slice(0, 4), from: addDays(yesterday, -29), to: yesterday };
  });
  const bounds = useMemo(() => periodBounds(rangeKey, today, pick), [rangeKey, today, pick]);
  return { rangeKey, setRangeKey, pick, setPick, bounds };
}
