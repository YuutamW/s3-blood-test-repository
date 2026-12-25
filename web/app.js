// Upload flow (spec section 3.3): checksum in the browser -> ticket from the server -> direct POST to S3.
const $ = (id) => document.getElementById(id);
const log = (m) => { $("log").textContent += m + "\n"; };
const result = (m, ok) => { $("result").textContent = m; $("result").className = ok ? "ok" : "err"; };

async function refresh() {
  const r = await fetch("/me");
  const me = await r.json();
  $("user").innerHTML = me.users.map((u) => `<option>${u}</option>`).join("");
  $("who").textContent = me.user_id ? "מחובר: " + me.user_id : "לא מחובר";
}

$("login").onclick = async () => {
  const r = await fetch("/login", { method: "POST", headers: { "Content-Type": "application/json" },
                                    body: JSON.stringify({ user_id: $("user").value }) });
  log("login -> " + r.status);
  refresh();
};

async function sha256Hex(file) {
  const buf = await crypto.subtle.digest("SHA-256", await file.arrayBuffer());
  return [...new Uint8Array(buf)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

$("upload").onclick = async () => {
  const file = $("file").files[0];
  if (!file) { result("לא נבחר קובץ", false); return; }
  result("", true);
  const sha256 = await sha256Hex(file);
  log(`file ${file.name}, ${file.size} bytes, ${file.type || "no type"}, sha256 ${sha256}`);

  const t = await fetch("/api/ticket", { method: "POST", headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ size: file.size, content_type: file.type, sha256 }) });
  const ticket = await t.json().catch(() => ({ error: "HTTP " + t.status }));
  log("ticket -> " + t.status + (ticket.error ? " " + ticket.error : " key " + ticket.key));
  if (!t.ok) { result("השרת סירב לתת כרטיס: " + (ticket.error || t.status), false); return; }

  const form = new FormData();
  for (const [k, v] of Object.entries(ticket.fields)) form.append(k, v);
  form.append("file", file);                       // the file must be the last field
  try {
    const s3 = await fetch(ticket.url, { method: "POST", body: form });
    log("S3 -> " + s3.status);
    if (s3.status === 201) result("התקבל. הקובץ ממתין לסריקה: " + ticket.key, true);
    else result("S3 סירב: " + s3.status + " " + (await s3.text()).slice(0, 300), false);
  } catch (e) {
    log("S3 error: " + e);
    result("ההעלאה ל-S3 נכשלה (בדקו את כלל ה-CORS של חדר ההמתנה)", false);
  }
};

refresh();
