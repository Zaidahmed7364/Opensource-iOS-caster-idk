/// The page a computer sees when it opens the phone's address.
enum ViewerPage {
    static let html = #"""
    <!doctype html>
    <html lang="en">
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width">
    <title>AnyCam</title>
    <style>
      :root { color-scheme: dark; }
      body { margin: 0; height: 100vh; display: flex; flex-direction: column;
             background: #111; color: #eee; font: 16px system-ui, sans-serif; }
      #picture { flex: 1; min-height: 0; width: 100%; object-fit: contain; }
      footer { padding: 12px 16px; background: #1c1c1c; }
      footer p { margin: 0 0 6px; }
      code { user-select: all; word-break: break-all; color: #9fd3ff; }
      form { margin: auto; padding: 24px; text-align: center; }
      input { font-size: 28px; width: 7em; text-align: center; letter-spacing: .15em; }
      button { font-size: 18px; margin-top: 16px; padding: 8px 20px; }
      [hidden] { display: none !important; }
    </style>
    <form id="ask" hidden>
      <p><label for="code">Type the access code shown on the phone</label></p>
      <p><input id="code" name="code" inputmode="numeric" maxlength="6" autocomplete="off" required autofocus></p>
      <p id="wrong" role="alert"></p>
      <button>Connect</button>
    </form>
    <img id="picture" alt="Live camera picture" hidden>
    <footer id="info" hidden>
      <p id="state" role="status">Connecting…</p>
      <p>Address for an OBS Browser source: <code id="address"></code></p>
    </footer>
    <script>
      const $ = id => document.getElementById(id);
      const options = new URLSearchParams(location.search);
      const code = options.get("code");
      const bare = options.has("obs");  // picture only, for OBS
      const query = "?code=" + encodeURIComponent(code || "");
      let live = false;

      function ask(message) {
        live = false;
        $("picture").removeAttribute("src");
        $("picture").hidden = $("info").hidden = true;
        $("ask").hidden = false;
        $("wrong").textContent = message;
      }
      function start() {
        // The changing number stops the browser reusing a dead stream.
        $("picture").src = "/video" + query + "&t=" + Date.now();
        live = true;
      }
      async function check() {
        try {
          const reply = await fetch("/status" + query, { signal: AbortSignal.timeout(4000) });
          if (reply.status === 403) return ask("That code did not work.");
          if (reply.status === 429) return ask("Too many wrong codes. Wait a minute, or tap New code on the phone.");
          if (!reply.ok) throw new Error(reply.status);
          const s = await reply.json();
          if (!live) start();
          $("state").textContent = `${s.device}, ${s.camera} camera, ${s.width} × ${s.height}`;
        } catch {
          live = false;
          $("state").textContent = "Lost the phone. Trying again…";
        }
        setTimeout(check, 3000);
      }
      if (code) {
        $("picture").hidden = false;
        $("info").hidden = bare;
        $("address").textContent = location.origin + "/" + query + "&obs=1";
        $("picture").onerror = () => { live = false; };
        check();
      } else {
        ask("");
      }
    </script>
    </html>
    """#
}
