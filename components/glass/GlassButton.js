"use client";

import { surface, hover, cx } from "./glass";

const SIZES = { sm: "glass-btn-sm", md: "glass-btn-md", lg: "glass-btn-lg" };

export function GlassButton({ variant = "light", size = "md", type = "button", className, children, ...rest }) {
  return (
    <button
      type={type}
      className={cx("glass-btn glass-focus-ring", surface(variant), hover(variant), SIZES[size] || SIZES.md, className)}
      {...rest}
    >
      {children}
    </button>
  );
}
