// Vault for Chrome: a hidden page the background worker opens for a moment to empty the clipboard
// after a copied secret's 60 seconds are up (a background worker has no clipboard of its own).
chrome.runtime.onMessage.addListener((msg, sender, reply) => {
  if (sender.id !== chrome.runtime.id || msg?.type !== "offscreen-clear-clipboard") return;
  const blank = (e) => { e.clipboardData.setData("text/plain", ""); e.preventDefault(); };
  document.addEventListener("copy", blank, { once: true });
  const ok = document.execCommand("copy");
  document.removeEventListener("copy", blank);
  reply({ ok });
});
