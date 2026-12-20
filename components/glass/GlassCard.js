"use client";

import { surface, hover, cx } from "./glass";

// A frosted panel. variant: "light" (white-based) or "dark" (black-based). interactive adds the hover state.
export function GlassCard({ variant = "light", interactive = true, className, children, ...rest }) {
  return (
    <div className={cx("glass-card", surface(variant), interactive && hover(variant), className)} {...rest}>
      {children}
    </div>
  );
}
