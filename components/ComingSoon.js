import PageHeader from "./PageHeader";

// Placeholder for pages that are not built yet.
// Replace the page's contents with real UI when you are ready.
export default function ComingSoon({ title, views = [] }) {
  return (
    <>
      <PageHeader title={title} />
      <section className="card">
        <p>This page is a placeholder.</p>
        {views.length ? (
          <p className="muted">
            Data is available through the <code>{views.join("</code>, <code>")}</code> view
            {views.length > 1 ? "s" : ""} of your organization&apos;s api schema.
          </p>
        ) : null}
        <p className="muted small">
          See docs/ARCHITECTURE.md for how to load data and build the page.
        </p>
      </section>
    </>
  );
}
