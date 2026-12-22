// "Save this login?" bar shown after you sign in or sign up somewhere new.
// The password itself never comes to this page; Vault already holds it for this tab.
(async () => {
  const d = await send({ type: "offer-data" });
  if (!d.ok) return send({ type: "offer-answer", answer: "later" });
  const upd = d.status === "update";
  $("#eyebrow").textContent = upd ? T("Vault · Update password") : T("Vault · Save login");
  $("#title").textContent = upd ? T("Update your {0} password?", d.title) : T("Save your {0} login?", d.title);
  $("#save").textContent = upd ? T("Update") : T("Save");
  Shown.restart();
  if (upd) {
    $("#fields").hidden = true;
    const u = $("#updUser"); u.hidden = false; u.textContent = `${d.username || T("No username")} · ${d.host}`;
    document.body.style.height = "auto";
  } else {
    $("#name").value = d.title;
    $("#user").value = d.username;
    $("#users").replaceChildren(...(d.usernames || []).map((u) => h("option", { value: u })));
  }
  $("#save").onclick = async () => {
    if (!Shown.ok()) return;
    $("#save").disabled = true;
    const r = await send({ type: "offer-answer", answer: "save", title: $("#name").value.trim(), username: upd ? undefined : $("#user").value.trim() });
    if (r && !r.ok) {
      $("#save").disabled = false; $("#save").textContent = T("Try again");
      $("#title").textContent = T(r.error) || T("Could not save. Is Vault unlocked?");
    }
  };
  $("#later").onclick = () => send({ type: "offer-answer", answer: "later" });
  $("#never").onclick = () => { if (Shown.ok()) send({ type: "offer-answer", answer: "never" }); };
  addEventListener("keydown", (e) => { if (e.key === "Escape") send({ type: "offer-answer", answer: "later" }); });
})();
