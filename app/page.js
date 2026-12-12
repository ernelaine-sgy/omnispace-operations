export default function Home() {
  return (
    <main style={{ maxWidth: 640, margin: "15vh auto", padding: "0 24px" }}>
      <h1>OmniSpace</h1>
      <p>The app is deployed. Check the Supabase connection at <a href="/api/health">/api/health</a>.</p>
    </main>
  );
}
