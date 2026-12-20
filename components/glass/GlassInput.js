"use client";

import { forwardRef, useId } from "react";
import { surface, hover, focus, cx } from "./glass";

export const GlassInput = forwardRef(function GlassInput({ variant = "light", label, id, className, ...rest }, ref) {
  const autoId = useId();
  const inputId = id ?? autoId;
  const input = (
    <input
      ref={ref}
      id={inputId}
      className={cx("glass-input", surface(variant), hover(variant), focus(variant), className)}
      {...rest}
    />
  );
  if (!label) return input;
  return (
    <div className="glass-field">
      <label htmlFor={inputId} className="glass-field-label">{label}</label>
      {input}
    </div>
  );
});
