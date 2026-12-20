"use client";

import { useState } from "react";
import Link from "next/link";
import { Menu, X } from "lucide-react";
import { surface, hover, cx } from "./glass";

// links: [{ label, href, active }]. Collapses to a menu button below 768px.
export function GlassNavbar({ brand, links = [], actions, variant = "light", sticky = true, className }) {
  const [open, setOpen] = useState(false);
  const linkClass = (active) => cx("glass-nav-link glass-focus-ring", hover(variant), active && "glass-nav-link-active");
  const renderLinks = () =>
    links.map((l) => (
      <Link key={l.href} href={l.href} className={linkClass(l.active)} aria-current={l.active ? "page" : undefined}>
        {l.label}
      </Link>
    ));

  return (
    <nav className={cx("glass-nav", sticky && "glass-nav-sticky", surface(variant), className)}>
      <div className="glass-nav-row">
        <div className="glass-nav-brand">{brand}</div>
        <div className="glass-nav-links">{renderLinks()}</div>
        {actions ? <div className="glass-nav-actions">{actions}</div> : null}
        <button
          type="button"
          className="glass-nav-toggle glass-focus-ring"
          aria-label={open ? "Close menu" : "Open menu"}
          aria-expanded={open}
          onClick={() => setOpen((v) => !v)}
        >
          {open ? <X size={20} aria-hidden="true" /> : <Menu size={20} aria-hidden="true" />}
        </button>
      </div>
      {open ? (
        <div className="glass-nav-menu">
          {renderLinks()}
          {actions ? <div>{actions}</div> : null}
        </div>
      ) : null}
    </nav>
  );
}
