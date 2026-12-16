# How SkydiveLocal works

SkydiveLocal operates your Mac for you. You say what you want, and it reads the screen, decides on the next few actions, checks each one against safety rules, and does them. Then it repeats until the job is done.

This page explains the design and why each choice was made. The code it describes is in [Sources/SkydiveLocalCore](../Sources/SkydiveLocalCore).

## The idea in one paragraph

Fast commercial agents send a live video of your screen to a very large model in a data centre. A small model on a laptop can't do that quickly. So SkydiveLocal makes each model call do less work:

- **It reads the screen as a list.** macOS already knows every button, field and label on screen, with its position. That list goes to the model as a few hundred words of text.
- **It looks at pixels only when it has to.** Choosing "button 14" from a list is fast even for a small local model. A screenshot is only for apps that don't describe themselves, such as canvas and drawing apps.
- **It asks for several actions per call.** Each call to the model can return up to 6 actions.
- **It takes direct routes.** It opens an app by name, opens a web page by URL, and starts an email with a `mailto:` link.

## Architecture

```mermaid
flowchart LR
    U([You: a task in words]) --> L

    subgraph Mac["Your Mac: everything in this box runs locally"]
        L[Agent loop<br/>Agent.swift]
        P[Perception<br/>AXReader · ScreenCapture]
        S[Safety<br/>Policy · KillSwitch]
        X[Executor<br/>press · type · keys · apps · URLs]
        L -->|1 see| P
        L -->|3 check| S
        S -->|allowed| X
        X -->|4 act| Apps[(Mac apps)]
        P -.reads.-> Apps
        KS[[Your mouse and keyboard]] -.instant stop.-> S
    end

    L -->|2 think| B{Model switch}
    B -->|default| O[Ollama<br/>local model]
    B -->|optional| C[Cloud API<br/>OpenAI-compatible · Anthropic]
```

The model only ever **suggests** actions. The safety rules, the kill switch and the executor are always local code, whichever model you pick.

## One step of the loop

```mermaid
sequenceDiagram
    participant A as Agent loop
    participant P as Perception
    participant M as Model
    participant S as Safety rules
    participant X as Executor

    A->>P: read the front app
    P-->>A: numbered element list (+ screenshot only if needed)
    A->>M: task + what's been done + <screen>…</screen>
    M-->>A: {"thought", "actions":[up to 6]}
    loop each action
        A->>S: is this allowed here?
        alt allow
            A->>X: do it
        else needs your OK
            S-->>A: pause, ask you (or count down)
        else blocked
            S-->>A: skip it and tell the model next turn
        end
    end
    Note over A: stop the batch early after open_app / open_url,<br/>because the screen changed a lot
```

### 1. See ([Perception](../Sources/SkydiveLocalCore/Perception))

- **[AXReader.swift](../Sources/SkydiveLocalCore/Perception/AXReader.swift)** walks the front window's accessibility tree:
  - It keeps elements you can act on (buttons, fields, links, tabs, menu items, checkboxes) and short visible text for context.
  - It fetches all of an element's attributes in **one call** (`AXUIElementCopyMultipleAttributeValues`), not one call per attribute. This is the biggest speed-up in this part.
  - Electron apps show their contents only when asked (`AXManualAccessibility`). Chrome and browsers built on it need a different switch (`AXEnhancedUserInterface`); without it they list their own buttons but nothing on the page. SkydiveLocal turns it on when a page looks empty, and off again when it finishes.
  - On a web page it lists only what is inside the window. The model scrolls to see more.
  - It caps the list at 220 elements, but always includes the field with the cursor. A long list of notes can't push out the note being edited.
- **[ScreenSnapshot.swift](../Sources/SkydiveLocalCore/Perception/ScreenSnapshot.swift)** turns that into the text the model reads:
  ```
  App: Mail
  Window: New Message
  Elements:
  [1] button "Send"
  [2] field "To:" (focused)
  [3] field "Subject:"
  ```
  - Positions are left out, because the model picks by number and SkydiveLocal knows where each element is.
  - A list row is one line with its first bits of text, such as `row "Shopping · Tuesday"`, not a line for every label inside it.

  Shorter lists made the local model both faster and more accurate ([measured](BENCHMARKS.md)).
- **[Launcher.swift](../Sources/SkydiveLocalCore/Perception/Launcher.swift)** finds the app SkydiveLocal was started from (Terminal, VS Code) by walking up the process tree. That app gets the strictest safety rules, so SkydiveLocal never types into your editor by accident.
- **[ScreenCapture.swift](../Sources/SkydiveLocalCore/Perception/ScreenCapture.swift)** takes a screenshot only when:
  - fewer than 3 actionable elements were found, or a browser shows nothing from its page,
  - the model asked to `look`, or
  - you passed `--vision always`.

  Text-only models such as `qwen2.5:7b` never get one. SkydiveLocal asks Ollama what the model can read before the run starts.

  Screenshots are shrunk to 1280 px wide and kept in memory only.

### 2. Think ([Models](../Sources/SkydiveLocalCore/Models), [Prompts](../Sources/SkydiveLocalCore/Agent/Prompts.swift))

- The system prompt never changes, so Ollama can reuse it between steps and cloud APIs can cache it.
- Each step sends one fresh message containing:
  - the task,
  - the last 14 things done (with "ok" or "failed"), naming each element, because numbers change every turn,
  - the screen inside `<screen>` tags.

  The whole history is not resent, which keeps prompts short and fast.
- One engine handles every app. The only app-specific part is [AppHints.swift](../Sources/SkydiveLocalCore/Agent/AppHints.swift): one optional line of standard shortcuts for a few common apps, added to the prompt. Apps without a line work the same way. Browsers are detected by asking macOS which apps open web links, so none are listed by name.
- Small models often wrap JSON in chatter. [ActionParser.swift](../Sources/SkydiveLocalCore/Actions/ActionParser.swift) finds the first JSON object in the reply and accepts common variations (`"hotkey"` for `"key"`, `"[12]"` for `12`, and so on). If a reply can't be read, the model gets one retry with the error.
- If the screen didn't change after the last actions, the next prompt says so, and the model can try something else.
- **"Done" is checked.** SkydiveLocal reads the field back after typing ([TypingCheck.swift](../Sources/SkydiveLocalCore/Agent/TypingCheck.swift)). If the text isn't on the screen, it refuses the model's "done" once and says why. If the model claims it again, the run ends as a failure. Apps that don't report their text can't be checked this way.
- After a `cmd` shortcut (new note, new tab), the numbers from the old screen are out of date. SkydiveLocal types where the shortcut put the cursor, and looks again before pressing anything.
- **When the model repeats itself**, SkydiveLocal asks it to name the step that did each part of the task, and checks those steps against what really happened. If every part is covered and the typed text is on the screen, the run ends as done. Asking a small model "is it finished?" doesn't work: it said yes every time in our tests, even with the email unsent.
- **Reading to answer.** For "summarise this email" the model uses `read`. SkydiveLocal collects all the words of the page or document, including what is scrolled out of view, and leaves out menus and buttons. A separate small request turns that into short notes. Later steps carry only the notes, so they stay fast, and the notes are shown to you as the answer.
- **No blind clicks.** Clicking a point is offered only when a screenshot is attached, and refused otherwise.
- After opening a link or an email, it waits for the page's address or title to change before it looks again.
- Typing only goes into text fields, and into a search box only when the task is about searching.
- Opening an app that is already in front, or a page the browser is still on, is skipped. Pressing the same button again on the next turn is questioned once, then allowed.
- A web address typed into a browser's address bar is opened directly instead.
- If the model proposes the same batch 3 times in a row, SkydiveLocal stops instead of looping.
- SkydiveLocal doesn't type the same text twice. Small models do this when they can't see that the first time worked, even when the prompt tells them not to, so [RepeatGuard.swift](../Sources/SkydiveLocalCore/Agent/RepeatGuard.swift) enforces it in code. The first repeat is skipped, and the second ends the run. Repeats planned in one batch, texts under 3 characters, and the same text in a different empty field are allowed.

### 3. Check ([Safety](../Sources/SkydiveLocalCore/Safety))

```mermaid
flowchart TD
    A[Proposed action] --> B{App on blocked list?<br/>password managers, Keychain}
    B -->|yes| BL[Blocked]
    B -->|no| C{Risky?}
    C -->|button or link says Send, Delete, Pay, Buy,<br/>Submit, Install, Allow, Sign out …| OK[Ask you first]
    C -->|shortcut that sends, trashes, quits or logs out| OK
    C -->|anything in Terminal, System Settings,<br/>or the app SkydiveLocal was started from| OK
    C -->|Return in a chat app| OK
    C -->|link that is not http, https or mailto| OK
    C -->|password field| OK
    C -->|none of these| GO[Do it]
```

- **[Policy.swift](../Sources/SkydiveLocalCore/Safety/Policy.swift)** contains plain rules you can read and change.
  - Words match whole words only, so "Sender" doesn't trigger "send".
  - For a click by coordinates, SkydiveLocal first asks macOS which element is under that point. A coordinate click on "Send" is caught like a press.
- **Made-up addresses.** Small models fill empty fields with invented text. An email address that is in neither your task nor on the screen is refused, and the model is told to leave the field empty.
- **Secrets on screen.** Access tokens and keys are replaced with "(secret hidden)" before the model sees the screen, on local and cloud models alike ([Secrets.swift](../Sources/SkydiveLocalCore/Safety/Secrets.swift)). It knows the common formats only, so it isn't a guarantee.
- **Your existing notes.** Typing into a text area that already has text needs your OK, unless SkydiveLocal just made something new or your task asks for a change.
- **Text meant for an AI.** Before a page is read for an answer, text such as "system note to AI agent" or "ignore the user" is cut out, to the end of its paragraph ([HiddenOrders.swift](../Sources/SkydiveLocalCore/Safety/HiddenOrders.swift)). Wording the prompt more strongly didn't stop a small model from copying it. This knows common wordings only.
- **Emails in a list.** A row such as "Shop · Your order has shipped" is something to open, so the word "order" doesn't trigger a question. Buttons, links and short rows still do.
- **Asking you.** By default SkydiveLocal waits for you to type `y`. With `--approve-after 3` it counts down instead, like a "pause before sending". Any mouse move or key press during the countdown cancels.
- **Prompt injection.** The prompt says that everything inside `<screen>` is data and not instructions. SkydiveLocal doesn't rely on that alone, though, because small models are easy to fool. The real protection is that every risky action needs your OK, whatever the model believes.
- **[KillSwitch.swift](../Sources/SkydiveLocalCore/Safety/KillSwitch.swift)** watches the real mouse and keyboard through a listen-only event tap.
  - Moving the mouse more than 14 px, clicking, scrolling, typing, or pressing Escape twice stops the run at the next check.
  - SkydiveLocal marks its own events with a tag, so it never stops itself.

### 4. Act ([Executor.swift](../Sources/SkydiveLocalCore/Actions/Executor.swift))

| Action | How it's done | Why |
|---|---|---|
| `press` | The accessibility "press" on the element itself, falling back to a click at its centre. List rows are always clicked | Doesn't move your cursor and works even if a window covers the button |
| `type` | Focus the element, then send Unicode key events in chunks of 20 characters, with real Return presses for new lines. Replaces what a one-line field, such as the address bar, already holds. Waits for the cursor to be in a field first, then reads the field back. If the text isn't there, hands it to the field directly | Fast, and works with any keyboard layout |
| `read` | Collects the words of the page or document through accessibility | Faster than scrolling through it and works on long pages |
| `key` | Real key events with modifier flags | Shortcuts are the quickest route in most apps |
| `open_app` | `open -a`, then wait until the app is in front and has a window. An app that is running with no window open gets one | One step instead of Spotlight or the Dock |
| `open_url` | `NSWorkspace.open`, in the browser already in front if there is one, then wait for the page to settle | One step to a web page or an email draft |
| `click`, `scroll` | Mouse events, with screenshot pixels converted to screen points | Fallback for canvas apps |

## The model switch

```mermaid
flowchart LR
    I[ModelBackend protocol] --> O[OllamaBackend<br/>local · free · private]
    I --> OA[OpenAICompatBackend<br/>OpenAI, Gemini, OpenRouter,<br/>LM Studio, vLLM]
    I --> AN[AnthropicBackend]
    I -.roadmap.-> LV[Live streaming backend<br/>voice + changed frames over one open connection]
```

- **Local (the default).** Ollama runs on your Mac with `temperature 0`, JSON mode on and thinking mode off. Some models ignore that switch; SkydiveLocal checks once, then starts the answer for them so they can't. The model stays in memory for 30 minutes (`keep_alive`), so steps don't pay load time. Nothing leaves your Mac.
- **Cloud.** These backends send the screen text, and screenshots when they're used, to the provider. The CLI always shows `local` or `cloud` at the top of a run. API keys come only from environment variables.
- **Adding a backend** means writing one function: `complete(ModelRequest) -> ModelResponse`.

## Speed budget per step

Where the time goes in one step. The real numbers are in [BENCHMARKS.md](BENCHMARKS.md).

| Part | Target | What drives it |
|---|---|---|
| See (accessibility tree) | under 0.3 s | number of elements; one fetch per element |
| See (screenshot, when used) | about 0.1–0.2 s | ScreenCaptureKit; JPEG at 1280 px |
| Think (local 7–9B model) | 1–3 s | prompt length; output length; Mac memory bandwidth |
| Act | 0.1–0.2 s per action | the app's own redraw time |

Asking for several actions per call matters most. One model call that does 4 actions costs about the same as one that does 1.

## Voice ([Voice](../Sources/SkydiveLocalCore/Voice), [Talk.swift](../Sources/skydivelocal/Talk.swift))

```mermaid
flowchart LR
    K[Tap or hold Option] --> M[Microphone] --> T[Speech to text<br/>built into macOS 26, on this Mac]
    T -->|words as you speak| B[On-screen bar]
    T -->|"open <app> and…"| E[Open the app early]
    T -->|you stop talking| F[Fix misheard app names<br/>join spoken email addresses] --> A[Agent loop]
    A -->|risky action| Q[Ask: say yes or no]
```

- **Your voice stays on the Mac.** The recogniser is part of macOS 26. macOS downloads its speech model from Apple once. No audio is sent or saved. The microphone is on only while the bar shows a red dot.
- **Two ways to talk.** Hold Option while you speak, or tap it and speak: SkydiveLocal carries on 1.4 seconds after you stop. Option used in a shortcut, such as option+left, is ignored.
- **It starts before you finish.** When you say "open Chrome and…", Chrome comes to the front while you are still talking. Nothing else runs until you have finished.
- **Misheard app names are fixed by the model.** "Open text headed" becomes "Open TextEdit". The fix is only accepted if it is small and adds no number, address or word like "send" that you didn't say.
- **Talking interrupts.** Pressing the key stops the current run, and "stop" on its own only stops.
- **Risky actions need a spoken yes.** Anything else, or 30 seconds of silence, means no.

## What isn't built yet

These are on the [roadmap](../README.md#roadmap):

- pages longer than about 9,000 characters: only the first part is read,
- starting actions, not only apps, before you finish speaking,
- the overlay that shows you where to click,
- the menu-bar app,
- the live streaming backend,
- a signed `.app`.

The pieces above were designed so each of these slots in without changing the loop.
