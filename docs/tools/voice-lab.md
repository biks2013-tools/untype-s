<voiceLab>
    <objective>
        A local web lab for trying speech-to-speech models by ear. A small server (TypeScript, no packages) serves two pages on 127.0.0.1: one for Google's Gemini Live models (model list, the service's full list of preset voices by language, voice language code, thinking level, instruction) and one for OpenAI's GPT-Live and Realtime models (model list, voice, transcription model, instruction). Each page talks with the model through the microphone, plays the answer, and writes down what was said on both sides. The provider keys stay in the server process.
    </objective>
    <command>
        node test_scripts/voice-lab/server.ts --port 8765 --env-file ~/.tool-agents/untype/.env
        (then open http://127.0.0.1:8765)
    </command>
    <info>
        Files: test_scripts/voice-lab/server.ts, index.html, gemini.html, openai.html, lab.css.
        Needs Node 22.18 or later (TypeScript is run directly by Node; no build, no dependencies).

        Command line parameters:
          --port <number>           The port at 127.0.0.1. Also VOICE_LAB_PORT. Required, no default: a missing port stops the server at start with a message.
          --google-api-key <key>    The Google AI Studio key (GOOGLE_API_KEY). Needed only for the Gemini page.
          --openai-api-key <key>    The OpenAI key (OPENAI_API_KEY). Needed only for the OpenAI page.
          --env-file <path>         An extra .env file, read after the local .env. It lets the keys already kept in ~/.tool-agents/untype/.env be used without copying them.

        Configuration (no setting has a default; a missing key gives an error naming it when its page is used):
          Folder ~/.tool-agents/voice-lab/ (mode 0700) with .env (mode 0600), holding VOICE_LAB_PORT, GOOGLE_API_KEY, OPENAI_API_KEY.
          Resolution, lowest to highest priority:
            1. The shell environment
            2. ~/.tool-agents/voice-lab/.env
            3. .env in the current directory
            4. The file given with --env-file
            5. Flags (--port, --google-api-key, --openai-api-key)

        Routes:
          GET /, /gemini, /openai                   The pages
          GET /api/gemini/models, /api/gemini/voices
          POST /api/gemini/token                    A single-use token for the browser
          GET /api/openai/models
          POST /api/openai/session                  Answers the browser's WebRTC offer
          Requests with an Origin other than the server's own are refused.

        Gemini page: the browser opens a WebSocket to the Live API (BidiGenerateContentConstrained) with the single-use token. It sends the same setup message untype sends (audio out, both transcriptions) plus the chosen speechConfig (voice, language code), the thinking level and the instruction.

        OpenAI page: WebRTC. The browser's offer is answered through the server, which holds the key. Choose a model (GPT-Live or Realtime), a voice, a transcription model and an instruction. The option "Without microphone" sends silence and lets a typed message be tried (Realtime: a user message; GPT-Live: text the model is asked to say).

        Examples:
          node test_scripts/voice-lab/server.ts --port 8765 --env-file ~/.tool-agents/untype/.env
          node test_scripts/voice-lab/server.ts --port 8765 --google-api-key "$GOOGLE_API_KEY"
          VOICE_LAB_PORT=8765 node test_scripts/voice-lab/server.ts
    </info>
</voiceLab>
