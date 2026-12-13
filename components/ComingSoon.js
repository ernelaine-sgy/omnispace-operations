import PageHeader from "./PageHeader";

// Placeholder for pages that are not built yet. `about` says what the page will hold,
// `blockedBy` says what it is waiting for (a milestone or an open decision).
export default function ComingSoon({ title, subtitle, about, blockedBy }) {
  return (
    <>
      <PageHeader title={title} subtitle={subtitle} />
      <section className="card">
        <p>{about || "This page is not built yet."}</p>
        {blockedBy ? <p className="muted small">Waiting for: {blockedBy}</p> : null}
      </section>
    </>
  );
}
