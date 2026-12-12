// voice-lab: local pages for trying speech-to-speech models by ear
// (Gemini Live, OpenAI GPT-Live and Realtime). The provider keys stay in
// this process: the Gemini page gets a single-use token, the OpenAI page
// has its WebRTC offer answered through here.
// Docs: docs/tools/voice-lab.md
import { createServer, type IncomingMessage, type ServerResponse } from 'node:http';
import { existsSync, mkdirSync, readFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));

function flag(name: string): string | undefined {
  const index = process.argv.indexOf(`--${name}`);
  if (index === -1) return undefined;
  const value = process.argv[index + 1];
  if (!value || value.startsWith('--')) throw new Error(`--${name} needs a value`);
  return value;
}

function dotenv(path: string): Record<string, string> {
  const values: Record<string, string> = {};
  for (const line of readFileSync(path, 'utf8').split('\n')) {
    const match = line.match(/^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)$/);
    if (!match) continue;
    values[match[1]] = match[2].trim().replace(/^(['"])(.*)\1$/, '$2');
  }
  return values;
}

// The tool's own settings folder exists from the first run on (private to the user).
mkdirSync(join(homedir(), '.tool-agents', 'voice-lab'), { recursive: true, mode: 0o700 });

// Lowest to highest: the shell, ~/.tool-agents/voice-lab/.env, ./.env, --env-file, flags.
const settings: Record<string, string | undefined> = { ...process.env };
const files = [join(homedir(), '.tool-agents', 'voice-lab', '.env'), resolve('.env')].filter(existsSync);
const given = flag('env-file');
if (given) {
  const path = resolve(given.replace(/^~(?=\/)/, homedir()));
  if (!existsSync(path)) throw new Error(`--env-file: ${path} does not exist`);
  files.push(path);
}
for (const file of files) {
  for (const [name, value] of Object.entries(dotenv(file))) {
    if (value) settings[name] = value;
  }
}
for (const [name, key] of [['port', 'VOICE_LAB_PORT'], ['google-api-key', 'GOOGLE_API_KEY'], ['openai-api-key', 'OPENAI_API_KEY']]) {
  const value = flag(name);
  if (value) settings[key] = value;
}

const port = Number(settings.VOICE_LAB_PORT);
if (!Number.isInteger(port) || port < 1 || port > 65535) {
  throw new Error('The port is not set: give --port <number> or VOICE_LAB_PORT.');
}
const origin = `http://127.0.0.1:${port}`;

function key(name: 'GOOGLE_API_KEY' | 'OPENAI_API_KEY'): string {
  const value = settings[name];
  if (!value) throw new Error(`${name} is not set (shell, ~/.tool-agents/voice-lab/.env, ./.env, --env-file or a flag).`);
  return value;
}

/** A provider's refusal, in its own words when it gives them. */
async function refusal(response: Response): Promise<Error> {
  const text = await response.text();
  let message = text.slice(0, 300);
  try {
    message = JSON.parse(text).error?.message ?? message;
  } catch {
    // Not JSON: the text itself is the message.
  }
  return new Error(`HTTP ${response.status}: ${message}`);
}

const google = 'https://generativelanguage.googleapis.com/v1beta';

async function googlePages(path: string, field: string): Promise<unknown[]> {
  const found: unknown[] = [];
  let page = '';
  do {
    const response = await fetch(`${google}/${path}${path.includes('?') ? '&' : '?'}pageSize=1000${page ? '&pageToken=' + encodeURIComponent(page) : ''}`, { headers: { 'x-goog-api-key': key('GOOGLE_API_KEY') } });
    if (!response.ok) throw await refusal(response);
    const body = await response.json() as Record<string, unknown>;
    found.push(...((body[field] as unknown[]) ?? []));
    // The voices list names it in snake case, the models list in camel case.
    page = ((body.nextPageToken ?? body.next_page_token) as string) ?? '';
  } while (page);
  return found;
}

let voices: unknown[] | null = null;

const routes: Record<string, (body: string) => Promise<unknown>> = {
  'GET /api/gemini/models': async () => {
    const models = await googlePages('models', 'models') as { name: string; displayName?: string; supportedGenerationMethods?: string[] }[];
    return models.filter((model) => model.supportedGenerationMethods?.includes('bidiGenerateContent')).map((model) => ({ id: model.name.replace(/^models\//, ''), name: model.displayName ?? '' }));
  },
  'GET /api/gemini/voices': async () => (voices ??= await googlePages('voices?type=prebuilt', 'voices')),
  'POST /api/gemini/token': async () => {
    const response = await fetch(`${google}/auth_tokens`, { method: 'POST', headers: { 'x-goog-api-key': key('GOOGLE_API_KEY'), 'Content-Type': 'application/json' }, body: JSON.stringify({ uses: 1 }) });
    if (!response.ok) throw await refusal(response);
    return { token: (await response.json() as { name: string }).name };
  },
  'GET /api/openai/models': async () => {
    const response = await fetch('https://api.openai.com/v1/models', { headers: { Authorization: `Bearer ${key('OPENAI_API_KEY')}` } });
    if (!response.ok) throw await refusal(response);
    const ids = ((await response.json() as { data: { id: string }[] }).data ?? []).map((model) => model.id).sort();
    return { live: ids.filter((id) => id.startsWith('gpt-live')), realtime: ids.filter((id) => id.includes('realtime')) };
  },
  // The browser's WebRTC offer, answered by OpenAI. `api`: "live" (GPT-Live) or "realtime".
  'POST /api/openai/session': async (body) => {
    const request = JSON.parse(body) as { api: string; sdp: string; session: Record<string, unknown> };
    if (typeof request.sdp !== 'string' || !request.sdp.trim() || typeof request.session !== 'object') {
      throw new Error('An SDP offer and a session are needed.');
    }
    const headers = { Authorization: `Bearer ${key('OPENAI_API_KEY')}` };
    if (request.api === 'live') {
      const response = await fetch('https://api.openai.com/v1/live/sessions', { method: 'POST', headers: { ...headers, 'Content-Type': 'application/json' }, body: JSON.stringify({ session: request.session, transport: { type: 'webrtc', sdp: request.sdp } }) });
      if (!response.ok) throw await refusal(response);
      return await response.json();
    }
    if (request.api === 'realtime') {
      const form = new FormData();
      form.set('sdp', request.sdp);
      form.set('session', JSON.stringify(request.session));
      const response = await fetch('https://api.openai.com/v1/realtime/calls', { method: 'POST', headers, body: form });
      if (!response.ok) throw await refusal(response);
      return { sdp: await response.text() };
    }
    throw new Error(`api must be live or realtime, not “${request.api}”.`);
  },
};

const pages: Record<string, [string, string]> = {
  '/': ['index.html', 'text/html; charset=utf-8'],
  '/gemini': ['gemini.html', 'text/html; charset=utf-8'],
  '/openai': ['openai.html', 'text/html; charset=utf-8'],
  '/lab.css': ['lab.css', 'text/css; charset=utf-8'],
};

function read(request: IncomingMessage): Promise<string> {
  return new Promise((done, failed) => {
    let body = '';
    request.on('data', (chunk) => {
      body += chunk;
      if (body.length > 1024 * 1024) failed(new Error('The request is too large.'));
    });
    request.on('end', () => done(body));
    request.on('error', failed);
  });
}

createServer(async (request: IncomingMessage, response: ServerResponse) => {
  const send = (status: number, type: string, body: string | Buffer) => {
    response.writeHead(status, { 'Content-Type': type, 'Cache-Control': 'no-store' });
    response.end(body);
  };
  try {
    const path = (request.url ?? '/').split('?')[0];
    const page = pages[path];
    const route = routes[`${request.method} ${path}`];
    if (request.method === 'GET' && page) {
      send(200, page[1], readFileSync(join(here, page[0])));
    } else if (route) {
      // Only this server's own pages may ask: the answers are made with the keys.
      if (request.headers.origin && request.headers.origin !== origin && request.headers.origin !== `http://localhost:${port}`) {
        send(403, 'application/json', JSON.stringify({ error: 'Unexpected origin.' }));
        return;
      }
      send(200, 'application/json', JSON.stringify(await route(request.method === 'POST' ? await read(request) : '')));
    } else {
      send(404, 'text/plain', 'not found');
    }
  } catch (error) {
    // The provider's or this server's own message; never a key.
    send(500, 'application/json', JSON.stringify({ error: error instanceof Error ? error.message : String(error) }));
  }
}).listen(port, '127.0.0.1', () => console.log(`voice-lab: ${origin}`));
