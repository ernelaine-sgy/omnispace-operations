"use client";

import { useState } from "react";
import { Upload } from "lucide-react";
import { apiRpc, explainApiError } from "../lib/platform";

function parseCsvText(text) {
  const lines = text
    .split(/\r?\n/)
    .map((l) => l.trim())
    .filter(Boolean);
  if (lines.length < 2) return [];
  const splitLine = (line) => {
    const out = [];
    let cur = "";
    let inQ = false;
    for (let i = 0; i < line.length; i++) {
      const ch = line[i];
      if (ch === '"' && line[i + 1] === '"') {
        cur += '"';
        i++;
      } else if (ch === '"') {
        inQ = !inQ;
      } else if (ch === "," && !inQ) {
        out.push(cur.trim());
        cur = "";
      } else {
        cur += ch;
      }
    }
    out.push(cur.trim());
    return out;
  };
  const headers = splitLine(lines[0]);
  return lines.slice(1).map((line) => {
    const vals = splitLine(line);
    const obj = {};
    headers.forEach((h, idx) => {
      if (h) obj[h] = vals[idx] ?? "";
    });
    return obj;
  });
}

export default function CsvImportPanel({ onImported }) {
  const [orgCode, setOrgCode] = useState("PSG");
  const [entity, setEntity] = useState("products");
  const [fileName, setFileName] = useState("");
  const [rows, setRows] = useState([]);
  const [idempotencyKey, setIdempotencyKey] = useState("");
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState({ tone: "", text: "" });

  async function onFileChange(e) {
    const file = e.target.files?.[0];
    if (!file) return;
    setFileName(file.name);
    const text = await file.text();
    const parsed = parseCsvText(text);
    setRows(parsed);
    setIdempotencyKey(`csv-${orgCode}-${entity}-${file.name}-${file.size}-${file.lastModified}`);
    setMsg({ tone: "", text: parsed.length ? `Parsed ${parsed.length} rows from ${file.name}.` : "No data rows found in CSV." });
  }

  async function submitImport(e) {
    e.preventDefault();
    if (!rows.length) return;
    setBusy(true);
    setMsg({ tone: "", text: "" });
    try {
      const res = await apiRpc("admin_import_csv_rows", {
        p_org_code: orgCode,
        p_entity: entity,
        p_rows: rows,
        p_idempotency_key: idempotencyKey || `csv-${orgCode}-${entity}-${Date.now()}`,
      });
      if (res?.duplicate) {
        setMsg({ tone: "good", text: `Duplicate upload skipped safely (batch ${res.batch_id} already succeeded).` });
      } else {
        setMsg({ tone: "good", text: `Imported ${rows.length} rows (batch ${res?.batch_id}).` });
        onImported?.();
      }
    } catch (err) {
      setMsg({ tone: "bad", text: explainApiError(err, "CSV Import")?.text || "CSV import failed." });
    } finally {
      setBusy(false);
    }
  }

  return (
    <section className="card">
      <div className="section-head">
        <h2><Upload size={16} aria-hidden="true" /> Idempotent CSV Import</h2>
        <span className="muted small">Requires Super Admin MFA (aal2) · Re-uploading the same file will not duplicate facts</span>
      </div>

      <form onSubmit={submitImport} className="olap-row" style={{ gap: "10px", flexWrap: "wrap", alignItems: "center" }}>
        <select value={orgCode} onChange={(e) => setOrgCode(e.target.value)} aria-label="Organization">
          <option value="PSG">ProSportsGear PH (PSG)</option>
          <option value="KPOP">KpopHAVEN PH (KPOP)</option>
          <option value="ZPU">ZPU Computers PH (ZPU)</option>
        </select>
        <select value={entity} onChange={(e) => setEntity(e.target.value)} aria-label="Entity">
          <option value="products">products</option>
          <option value="order_lines">order_lines</option>
          <option value="returns">returns</option>
          <option value="expenses">expenses</option>
          <option value="targets">targets</option>
          <option value="inventory_snapshots">inventory_snapshots</option>
        </select>
        <input type="file" accept=".csv,text/csv" onChange={onFileChange} aria-label="Select CSV file" />
        <button type="submit" className="btn btn-primary" disabled={busy || !rows.length}>
          {busy ? "Importing…" : `Import ${rows.length || ""} rows`}
        </button>
      </form>

      {msg.text ? <p className={`mt-2 small ${msg.tone === "bad" ? "error" : "muted"}`}>{msg.text}</p> : null}

      {rows.length ? (
        <div className="scroll mt-3">
          <p className="muted small">Preview (first 5 rows of {fileName}, key: <code>{idempotencyKey}</code>):</p>
          <pre className="json-box">{JSON.stringify(rows.slice(0, 5), null, 2)}</pre>
        </div>
      ) : null}
    </section>
  );
}
