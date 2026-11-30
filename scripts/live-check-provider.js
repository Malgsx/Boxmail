// Provision one disposable account through the real service's local WebSocket.
// Both OAuth and Gmail are served by upstream's gmail-fixture.ts on 127.0.0.1.
import { createHash, randomBytes } from "node:crypto";

const [origin, config, account] = process.argv.slice(2);
const service = "ws://127.0.0.1:49790/api/connect";
const recipient = "alpha@inbox-fixture.invalid";
const callback = "http://127.0.0.1:38921/v1/oauth/google/callback";

function requireThat(condition, message) {
    if (!condition) throw new Error(message);
}

async function authorizationRedirect(address) {
    const url = new URL(address);
    requireThat(url.origin === origin && url.pathname === "/oauth/authorize", "OAuth origin/path mismatch");
    const response = await fetch(url, { redirect: "manual" });
    requireThat(response.status === 302, "OAuth did not return a redirect");
    const next = new URL(response.headers.get("location"));
    requireThat(next.origin + next.pathname === callback, "callback did not match");
    // The engine handles this URL via GoogleRedirect. Never follow or print it.
    return next;
}

async function seedMailbox() {
    const settings = Object.fromEntries((await Bun.file(config).text()).trim().split("\n").map(line => {
        const split = line.indexOf("=");
        return [line.slice(0, split), line.slice(split + 1)];
    }));
    const verifier = randomBytes(32).toString("base64url");
    const state = randomBytes(16).toString("base64url");
    const authorize = new URL("/oauth/authorize", origin);
    authorize.search = new URLSearchParams({
        client_id: settings.GOOGLE_CLIENT_ID, scope: "https://www.googleapis.com/auth/gmail.modify",
        redirect_uri: callback, response_type: "code", state,
        code_challenge: createHash("sha256").update(verifier).digest("base64url"), code_challenge_method: "S256",
    });
    const redirect = await authorizationRedirect(authorize);
    requireThat(redirect.searchParams.get("state") === state, "unexpected fixture OAuth state");
    const tokenResponse = await fetch(origin + "/oauth/token", {
        method: "POST", redirect: "error",
        body: new URLSearchParams({
            grant_type: "authorization_code", code: redirect.searchParams.get("code"), code_verifier: verifier,
            client_id: settings.GOOGLE_CLIENT_ID, client_secret: settings.GOOGLE_CLIENT_SECRET, redirect_uri: callback,
        }),
    });
    requireThat(tokenResponse.ok, "fixture token request failed");
    const { access_token: token } = await tokenResponse.json();
    async function create(path, body) {
        const response = await fetch(origin + "/gmail/v1/users/me/" + path, {
            method: "POST", redirect: "error",
            headers: { Authorization: "Bearer " + token, "Content-Type": "application/json" },
            body: JSON.stringify(body),
        });
        requireThat(response.ok, "fixture could not seed " + path);
        return response.json();
    }
    const raw = [
        "From: Beta <beta@inbox-fixture.invalid>", "To: Alpha <" + recipient + ">",
        "Subject: LiveCheck loopback reply parent", "Message-ID: <live-check-parent@inbox-fixture.invalid>",
        "Date: " + new Date().toUTCString(), "MIME-Version: 1.0", "Content-Type: text/plain; charset=utf-8",
        "", "This parent was seeded in the loopback fixture.", "",
    ].join("\r\n");
    const message = await create("messages", { raw: Buffer.from(raw).toString("base64url"), labelIds: ["INBOX", "UNREAD"] });
    await create("labels", { name: "LiveCheck Box", labelListVisibility: "labelShow", messageListVisibility: "show" });
    requireThat(message.id && message.threadId, "fixture did not return the seed IDs");
}

async function addAccount(secret) {
    const socket = new WebSocket(service, { headers: { Authorization: "Bearer " + secret }, proxy: undefined });
    try {
        await new Promise((resolve, reject) => {
            let authorized = false;
            const send = (id, command) => socket.send(JSON.stringify({ id, command }));
            socket.addEventListener("error", () => reject(new Error("local WebSocket error")));
            socket.addEventListener("close", () => reject(new Error("local WebSocket closed")));
            socket.addEventListener("message", async ({ data }) => {
                try {
                    const frame = JSON.parse(data);
                    switch (frame.type) {
                        case "hello":
                            requireThat(frame.local === true && frame.protocol === 1, "unexpected local WebSocket principal");
                            break;
                        case "ready":
                            send(1, { Add: { Google: { name: account, oauth_config: config, api_base: origin, paste: true } } });
                            break;
                        case "authorization": {
                            requireThat(frame.authorization.request === 1 && !authorized, "unexpected OAuth event");
                            authorized = true;
                            const next = await authorizationRedirect(frame.authorization.url);
                            send(2, { GoogleRedirect: { request: 1, url: next.toString() } });
                            break;
                        }
                        case "reply":
                            if (frame.id === 1) {
                                const answer = frame.result.ok;
                                requireThat(authorized && (answer === "Connected" || answer === "ConnectedReadOnly"),
                                    "service rejected fixture Add: " + (frame.result.err === "Invalid" ? "Invalid" : "unexpected result"));
                                resolve();
                            } else if (frame.id === 2) {
                                requireThat(frame.result.ok === "RedirectReceived", "service rejected fixture callback");
                            }
                    }
                } catch (error) {
                    reject(error);
                }
            });
        });
    } finally {
        socket.close();
    }
}

try {
    requireThat(/^http:\/\/127\.0\.0\.1:[1-9][0-9]{0,4}$/.test(origin), "fixture must be on 127.0.0.1");
    const secret = (await Bun.stdin.text()).trim();
    await seedMailbox();
    await addAccount(secret);
    console.log("fixture seeded and connected");
} catch {
    // Network and JSON parser exceptions may contain OAuth credentials or URLs.
    console.log("fixture provisioning failed");
    process.exitCode = 1;
}
