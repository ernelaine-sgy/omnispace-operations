# Glass components

GlassCard, GlassButton, GlassInput, GlassModal and GlassNavbar, each in a light (white-based) and dark (black-based) variant.
Styles are utility classes in `app/glass.css` (loaded in `app/layout.js`): `glass-light`, `glass-dark`, their `-hover` and `-focus` partners, and layout classes per component.

Glass needs something colourful behind it to blur, such as the app's ambient backdrop.

```jsx
import { GlassCard, GlassButton, GlassInput, GlassModal, GlassNavbar } from "../components/glass"; // path relative to your file

<GlassNavbar brand="OmniSpace" links={[{ label: "Home", href: "/", active: true }]} actions={<GlassButton size="sm">Sign in</GlassButton>} />
<GlassCard variant="dark">
  <GlassInput variant="dark" label="Search" placeholder="Type…" />
  <GlassButton variant="dark" onClick={() => setOpen(true)}>Open</GlassButton>
</GlassCard>
<GlassModal open={open} onClose={() => setOpen(false)} title="Details">…</GlassModal>
```
