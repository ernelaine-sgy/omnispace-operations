// Page heading for the screens not yet on components/ui.js: the portal design's page title.
export default function PageHeader({ title, subtitle }) {
  return (
    <div className="page-title">
      <div>
        <h1>{title}</h1>
        {subtitle ? <p>{subtitle}</p> : null}
      </div>
    </div>
  );
}
