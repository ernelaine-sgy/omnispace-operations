// Shared class helpers for the glass components. Classes live in app/glass.css.

export const GLASS_VARIANTS = ["light", "dark"];

const pick = (variant) => (variant === "dark" ? "dark" : "light");

export const surface = (variant) => `glass-${pick(variant)}`;
export const hover = (variant) => `glass-${pick(variant)}-hover`;
export const focus = (variant) => `glass-${pick(variant)}-focus`;

export const cx = (...classes) => classes.filter(Boolean).join(" ");
