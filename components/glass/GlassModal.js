"use client";

import { useEffect, useState } from "react";
import { createPortal } from "react-dom";
import { X } from "lucide-react";
import { surface, cx } from "./glass";

// Closes on Escape and on a click outside the panel. Locks page scroll while open.
export function GlassModal({ open, onClose, title, variant = "light", className, children }) {
  const [mounted, setMounted] = useState(false);
  useEffect(() => setMounted(true), []);

  useEffect(() => {
    if (!open) return undefined;
    const onKey = (e) => { if (e.key === "Escape") onClose?.(); };
    document.addEventListener("keydown", onKey);
    const previous = document.body.style.overflow;
    document.body.style.overflow = "hidden";
    return () => {
      document.removeEventListener("keydown", onKey);
      document.body.style.overflow = previous;
    };
  }, [open, onClose]);

  if (!open || !mounted) return null;

  return createPortal(
    <div className="glass-modal-layer">
      <div className="glass-modal-backdrop" onClick={onClose} aria-hidden="true" />
      <div role="dialog" aria-modal="true" aria-label={title} className={cx("glass-modal", surface(variant), className)}>
        {title ? <h2 className="glass-modal-title">{title}</h2> : null}
        <button type="button" onClick={onClose} aria-label="Close" className="glass-modal-close glass-focus-ring">
          <X size={18} aria-hidden="true" />
        </button>
        {children}
      </div>
    </div>,
    document.body,
  );
}
