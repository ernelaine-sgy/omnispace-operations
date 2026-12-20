"use client";

// Category mapping (Enterprise BI specification 10 "Standardization: product mappings"; 11 "governed semantic layer").
// Each store's own category label maps to a warehouse category under the store's department. Changing a mapping moves
// the store's products at once (facts are untouched), needs a verified MFA session, and is recorded in the audit log.

import { useEffect, useState } from "react";
import { apiRpc, apiSelect, explainApiError } from "../lib/platform";
import { countFmt, dateTimeLabel } from "../lib/format";

export default function CategoryMapPanel() {
  const [rows, setRows] = useState(null);
  const [error, setError] = useState(null);
  const [edit, setEdit] = useState(null);
  const [name, setName] = useState("");
  const [busy, setBusy] = useState(false);
  const [done, setDone] = useState(null);

  const load = () =>
    apiSelect("v_category_map", { order: "org_code", ascending: true, limit: 1000 })
      .then((r) => {
        setRows(r);
        setError(null);
      })
      .catch((e) => setError(explainApiError(e, "Category mapping")));
  useEffect(() => {
    load();
  }, []);

  async function save(e) {
    e.preventDefault();
    setBusy(true);
    try {
      const res = await apiRpc("admin_map_category", { p_org_code: edit.org_code, p_source_category: edit.source_category, p_category_name: name });
      setDone(`${edit.org_code} “${edit.source_category}” now rolls up under “${name}”; ${res?.products_moved ?? 0} products moved.`);
      setEdit(null);
      load();
    } catch (err) {
      setError(explainApiError(err, "Category mapping"));
    } finally {
      setBusy(false);
    }
  }

  return (
    <section className="card">
      <div className="section-head">
        <h2>Category Mapping</h2>
        <p className="muted small">How each organization's own category labels roll up in the warehouse. Changes need MFA and are audited.</p>
      </div>
      {error ? <p className={error.kind === "missing" ? "info-banner" : "form-error"}>{error.text}</p> : null}
      {done ? (
        <p className="info-banner" role="status">
          {done}
        </p>
      ) : null}
      {rows ? (
        rows.length ? (
          <div className="table-wrap" tabIndex={0} role="region" aria-label="Category mapping">
            <table>
              <thead>
                <tr>
                  <th scope="col">Organization</th>
                  <th scope="col">Organization's label</th>
                  <th scope="col">Warehouse category</th>
                  <th scope="col">Department</th>
                  <th scope="col" className="r">Products</th>
                  <th scope="col">Changed</th>
                  <th scope="col" />
                </tr>
              </thead>
              <tbody>
                {rows.map((r) => (
                  <tr key={`${r.org_code}-${r.source_category}`}>
                    <td>{r.org_code}</td>
                    <td>{r.source_category}</td>
                    <td>
                      {edit && edit.org_code === r.org_code && edit.source_category === r.source_category ? (
                        <form onSubmit={save} className="inline-form">
                          <label className="sr-only" htmlFor="cat-name">
                            Warehouse category
                          </label>
                          <input id="cat-name" value={name} onChange={(e) => setName(e.target.value)} required maxLength={120} />
                          <button type="submit" className="btn btn-primary" disabled={busy}>
                            Save
                          </button>
                          <button type="button" className="btn btn-ghost" onClick={() => setEdit(null)}>
                            Cancel
                          </button>
                        </form>
                      ) : (
                        r.category_name
                      )}
                    </td>
                    <td>{r.department_name}</td>
                    <td className="r">{countFmt(r.products)}</td>
                    <td>{dateTimeLabel(r.updated_at)}</td>
                    <td>
                      {!edit ? (
                        <button
                          type="button"
                          className="btn btn-ghost"
                          onClick={() => {
                            setEdit(r);
                            setName(r.category_name);
                            setDone(null);
                          }}
                        >
                          Change
                        </button>
                      ) : null}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        ) : (
          <p className="muted small">No category labels have arrived from the organizations yet.</p>
        )
      ) : null}
    </section>
  );
}
