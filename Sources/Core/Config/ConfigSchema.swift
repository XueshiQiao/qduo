import Foundation

/// The JSON Schema written next to the config file.
///
/// JSON has no comments, and that is the one real cost of choosing it for a file
/// people edit. A schema buys back more than comments would: an editor offers
/// completion for every key, lists the allowed values of an enum, shows the
/// documentation on hover, and marks a mistake as you type it. And unlike
/// comments, none of it is lost when the app rewrites the file.
///
/// It is regenerated on every launch, so it can never drift behind the app.
enum ConfigSchema {

    static let json = """
    {
      "$schema": "http://json-schema.org/draft-07/schema#",
      "title": "Selection popup configuration",
      "description": "Everything in the app's Settings window. Edit it by hand if you like — the app reads this file at launch, so changes take effect the next time it starts. API keys are NOT here; they live in the macOS Keychain, so this file holds no secrets and can be committed. Note that an action of kind \\"script\\" runs a shell command: read a config from someone else before using it (the app also asks before a script runs for the first time).",
      "type": "object",
      "properties": {
        "$schema": { "type": "string" },
        "version": {
          "type": "integer",
          "description": "Format version of this file. Written by the app; leave it alone."
        },

        "general": {
          "type": "object",
          "description": "App-wide settings.",
          "properties": {
            "language": {
              "type": ["string", "null"],
              "enum": ["en", "zh-Hans", null],
              "description": "Interface language. null means follow the system."
            },
            "analytics": {
              "type": "boolean",
              "description": "Share anonymous usage statistics. No selected text, paths or personal data are ever sent."
            }
          },
          "additionalProperties": true
        },

        "popup": {
          "type": "object",
          "description": "The popup that appears when you select text.",
          "properties": {
            "enabled": {
              "type": "boolean",
              "description": "false = paused: selecting text does not open the popup, as after Pause in the menu bar. The popup hotkey and the screenshot-OCR hotkey still work. Default true."
            },
            "style": {
              "type": "string",
              "enum": ["capsule", "liquidGlass", "donut"],
              "description": "capsule = a bar above the selection. liquidGlass / donut = a ring centred on the cursor (donut is the 3D glass ring). The old \\"wheel\\" value still loads, as liquidGlass with dividers on."
            },
            "autoExpandHeight": {
              "type": "boolean",
              "description": "Let a result panel grow to fit its text (up to a maximum, then scroll). Width is always fixed."
            },
            "resultFontSize": {
              "type": "number", "minimum": 11, "maximum": 20,
              "description": "Base font size of the rendered result."
            },
            "readingHighlight": {
              "type": "string", "enum": ["pill", "marker", "solid", "karaoke"],
              "description": "How the reading window marks the word being spoken: pill = a rounded pill behind the word, marker = a highlighter stroke across its lower half, solid = an accent-colour pill with the word in white, karaoke = unread text faded and the spoken word in the accent colour."
            },
            "compareView": {
              "type": "string", "enum": ["diff", "result"],
              "description": "What an action whose output is \\"compare\\" shows first: diff = the selection above the result with the changes marked, result = the result alone. The switch in the popup changes it. Default diff."
            },
            "hotKeyEnabled": {
              "type": "boolean",
              "description": "Register the popup hotkey: select text, press it, and the popup opens. Works while paused, in excludedApps and in address bars — it is pressed on purpose. Paused + hotkey = the popup opens only when asked. Default false."
            },
            "hotKey": {
              "type": "string",
              "pattern": "^(([a-zA-Z0-9]+\\\\+)*[a-zA-Z0-9]+)?$",
              "description": "The popup hotkey, written the way it is spoken, e.g. \\"opt+x\\". Empty = none recorded yet (there is no default). Same key names as ocr.hotKey: a-z, 0-9, f1-f20, space, return, tab, escape, delete, forwarddelete, home, end, pageup, pagedown, left, right, up, down, minus, equal, leftbracket, rightbracket, backslash, semicolon, quote, comma, period, slash, grave, keypadenter, keypad0, keypad1, keypad2, keypad3, keypad4, keypad5, keypad6, keypad7, keypad8, keypad9, keypaddecimal, keypadplus, keypadminus, keypadmultiply, keypaddivide, keypadequals, keypadclear, help. It cannot be the same combo. A modifier name written twice (\\"cmd+cmd\\", \\"ctrl+ctrl\\", \\"opt+opt\\", \\"shift+shift\\") means pressing that key twice. Only popup.hotKey and ocr.hotKey take that form, not the action field keys. An older build reading it turns popup.hotKey into unset and ocr.hotKey back to Cmd-Shift-S."
            },
            "simulateCopy": {
              "type": "boolean",
              "description": "When an app does not hand over the selection directly, press Cmd+C for you and read the clipboard (restored afterwards). Needed for most browsers and Electron apps. Default true."
            },
            "ignoreAddressBars": {
              "type": "boolean",
              "description": "Selecting text in a browser's address bar (Chrome and other Chromium browsers, Safari) does not open the popup. Default true."
            },
            "copyFirstApps": {
              "type": "array", "items": { "type": "string" },
              "description": "Bundle IDs of apps whose selection is read by pressing Cmd+C even though they hand it over directly, because what they hand over loses something: Chrome drops the line breaks between paragraphs. The clipboard is restored afterwards. No effect while simulateCopy is false. Written with the built-in list (Chrome) the first time it is missing."
            },
            "terminalApps": {
              "type": "array", "items": { "type": "string" },
              "description": "Bundle IDs of terminals where a program running inside (herdr, tmux with mouse mode, vim) may select and copy text by itself. Selecting there reads the clipboard when it changes during the drag. Written with the built-in list the first time it is missing."
            },
            "excludedApps": {
              "type": "array", "items": { "type": "string" },
              "description": "Bundle IDs of apps where selecting text never opens the popup, e.g. \\"com.microsoft.Excel\\". The screenshot-OCR hotkey still works in them."
            }
          },
          "additionalProperties": true
        },

        "wheel": {
          "type": "object",
          "description": "Geometry of the Liquid ring (popup.style liquidGlass). 3D Glass has its own copy in donut. Sizes are in points.",
          "properties": {
            "outerRadius": { "type": "number", "minimum": 90, "maximum": 170,
              "description": "Outer edge of the main ring." },
            "innerRadius": { "type": "number", "minimum": 28, "maximum": 140,
              "description": "The hole in the middle. Kept at least 26 below outerRadius." },
            "subSeam": { "type": "number", "minimum": 0, "maximum": 20,
              "description": "Gap between the main ring and a group's second ring." },
            "subThickness": { "type": "number", "minimum": 34, "maximum": 72,
              "description": "Band width of the second ring." },
            "subItemWidth": { "type": "number", "minimum": 40, "maximum": 110,
              "description": "Width of one item of the second ring, measured along the ring. Default 60." },
            "showIcons": { "type": "boolean", "description": "Draw each action's icon." },
            "showLabels": { "type": "boolean", "description": "Draw each action's name." },
            "autoHideOnExit": { "type": "boolean",
              "description": "Dismiss the ring when the pointer leaves it." },
            "liquidDividers": { "type": "boolean",
              "description": "Liquid style: draw hairline dividers between slices." },
            "appear": { "type": "string", "enum": ["none", "sweep", "spin", "bloom", "swell", "wash", "deal"],
              "description": "How the ring comes in (Liquid and 3D styles). none = all at once; sweep = fades in clockwise from the first slice, with soft ends (Liquid only); spin = grows in while turning in from 150° back; bloom = a thin band round the hole widens outward; swell = a thin band on the centre line swells both ways; wash = a soft edge travels from the hole out to the rim; deal = the ring grows in and the icons slide out from the centre. Off by default: the user turns it on." },
            "appearSpeed": { "type": "number", "minimum": 0.1, "maximum": 1.25,
              "description": "Liquid and 3D styles: how fast the entrance plays. 1 = normal (the sweep takes about 0.67 s), 1.25 = a little faster, 0.1 = ten times slower. Default 1." },
            "donutDividers": { "type": "boolean",
              "description": "3D style: carve a groove between neighbouring slices. Default false." }
          },
          "additionalProperties": true
        },

        "donut": {
          "type": "object",
          "description": "Geometry of the 3D Glass ring (popup.style donut), separate from Liquid's in wheel. Same knobs and ranges as wheel. Sizes are in points.",
          "properties": {
            "outerRadius": { "type": "number", "minimum": 90, "maximum": 170 },
            "innerRadius": { "type": "number", "minimum": 28, "maximum": 140 },
            "subSeam": { "type": "number", "minimum": 0, "maximum": 20 },
            "subThickness": { "type": "number", "minimum": 34, "maximum": 72 },
            "subItemWidth": { "type": "number", "minimum": 40, "maximum": 110 },
            "showIcons": { "type": "boolean" },
            "showLabels": { "type": "boolean" },
            "autoHideOnExit": { "type": "boolean" }
          },
          "additionalProperties": true
        },

        "capsule": {
          "type": "object",
          "description": "The capsule bar (popup.style capsule). Sizes are in points.",
          "properties": {
            "iconSize": { "type": "number", "minimum": 11, "maximum": 24,
              "description": "Size of each button's icon." },
            "labelSize": { "type": "number", "minimum": 8, "maximum": 14,
              "description": "Size of each button's name." },
            "border": { "type": "boolean",
              "description": "Draw a very thin outline around the bar and its dropdown. Default true." }
          },
          "additionalProperties": true
        },

        "ocr": {
          "type": "object",
          "description": "Press a hotkey, drag a box over anything on screen, get the text out of it. Needs the Screen Recording permission.",
          "properties": {
            "enabled": { "type": "boolean", "description": "Register the hotkey." },
            "autoCopy": { "type": "boolean",
              "description": "Also put the recognized text on the clipboard." },
            "hotKey": {
              "type": "string",
              "pattern": "^([a-zA-Z0-9]+\\\\+)*[a-zA-Z0-9]+$",
              "description": "Written the way it is spoken, e.g. \\"shift+cmd+s\\". Modifiers: ctrl, opt, shift, cmd. Keys: a-z, 0-9, f1-f20, space, return, tab, escape, delete, forwarddelete, home, end, pageup, pagedown, left, right, up, down, minus, equal, leftbracket, rightbracket, backslash, semicolon, quote, comma, period, slash, grave, keypadenter, keypad0, keypad1, keypad2, keypad3, keypad4, keypad5, keypad6, keypad7, keypad8, keypad9, keypaddecimal, keypadplus, keypadminus, keypadmultiply, keypaddivide, keypadequals, keypadclear, help. A modifier name written twice (\\"cmd+cmd\\", \\"ctrl+ctrl\\", \\"opt+opt\\", \\"shift+shift\\") means pressing that key twice. Only popup.hotKey and ocr.hotKey take that form, not the action field keys. An older build reading it turns popup.hotKey into unset and ocr.hotKey back to Cmd-Shift-S."
            }
          },
          "additionalProperties": true
        },

        "suggest": {
          "type": "object",
          "description": "Recommending actions that suit the selection. Each action's own condition is its suggest field.",
          "properties": {
            "enabled": { "type": "boolean",
              "description": "Show the Recommended button, which holds up to three actions that suit the selection, on the ring and the capsule. Worked out on this Mac. Default true." },
            "position": { "type": "string", "enum": ["first", "last"],
              "description": "Where that button is among the others. Default first." },
            "next": { "type": "boolean",
              "description": "Under a result, show the actions that suit it, to run them on it. Default true." },
            "offerOthers": { "type": "boolean",
              "description": "Also recommend what is not in the list: QDuo's own actions and those of installed plugins, when the text clearly calls for them (JSON, Base64, spaces around the text). Default true." },
            "muted": { "type": "array", "items": { "type": "string" },
              "description": "Of those, the ones never to recommend, by id. Written by Settings." },
            "jev": { "type": "boolean",
              "description": "Ask TypeSafe's Jev about conditions that are only a sentence (a film title). Asked every time the popup opens; sends the first 500 characters of the selection, never what looks like a password, key or card number. Needs a key, which is kept in the Keychain. Default false." },
            "autoWrite": { "type": "boolean",
              "description": "When an action is added or changed, have the default model write its suggest from what the action does. The action's name and prompt are sent, never a selection. Default true." }
          },
          "additionalProperties": true
        },

        "history": {
          "type": "object",
          "description": "The History page: every action run from the popup, kept on this Mac only (~/Library/Application Support/<baseID>/history.sqlite).",
          "properties": {
            "enabled": { "type": "boolean", "description": "Record runs. Default true." },
            "retentionDays": { "type": "integer", "minimum": 0,
              "description": "Days a record is kept; 0 keeps them forever (the default)." },
            "recordCopy": { "type": "boolean", "description": "Record the Copy action too. Default true." },
            "excludedApps": {
              "type": "array", "items": { "type": "string" },
              "description": "Bundle ids of apps whose selections are never recorded. Starts with the common password managers."
            }
          },
          "additionalProperties": true
        },

        "webPreview": {
          "type": "object",
          "description": "Settings for the 'web preview' kind of action.",
          "properties": {
            "fallbackToSearch": { "type": "boolean",
              "description": "When the selection holds no link, search the web for the text instead." },
            "searchEngine": { "type": "string", "enum": ["bing", "google", "duckduckgo"] }
          },
          "additionalProperties": true
        },

        "models": {
          "type": "object",
          "description": "The default model for AI actions. The API key is NOT here — it is in the Keychain.",
          "properties": {
            "provider": { "type": "string", "enum": ["deepseek", "openai", "anthropic", "gemini", "doubao", "alibaba", "ollama", "magpie", "custom"],
              "description": "Which service. custom = any other service, at custom.apiURL, called through custom.format. Changing this in Settings resets model and apiURL to that provider's defaults." },
            "model": { "type": "string", "description": "Model id, as the provider spells it. Settings offers the provider's own list." },
            "apiURL": { "type": "string", "description": "The provider's address. Any shape works: the bare host, the versioned root (…/v1) or the full chat address copied from the provider's docs." },
            "custom": {
              "type": "object",
              "description": "The custom provider: a service QDuo has no preset for, such as a gateway (OpenRouter, LM Studio) or a company proxy.",
              "properties": {
                "apiURL": { "type": "string", "description": "Its address, e.g. http://localhost:1234/v1." },
                "model": { "type": "string", "description": "Its model, kept for when custom is picked again." },
                "format": { "type": "string", "enum": ["openai", "anthropic", "gemini"],
                  "description": "The standard it speaks: openai (Chat Completions), anthropic (Messages) or gemini (generateContent)." }
              },
              "additionalProperties": true
            },
            "thinking": { "type": "string",
              "description": "Reasoning effort. Which values are allowed depends on the provider; anything it does not support is clamped. Use \\"none\\" for fast results." }
          },
          "additionalProperties": true
        },

        "speech": {
          "type": "object",
          "description": "Readers for the speak action. API keys are NOT here — they are in the Keychain.",
          "properties": {
            "defaultReader": { "type": "string",
              "description": "The id of the reader speak actions use unless they name one. \\"system\\" = the macOS system voice." },
            "readers": {
              "type": "array",
              "description": "Cloud voices set up in Settings › Speech.",
              "items": {
                "type": "object",
                "properties": {
                  "id": { "type": "string" },
                  "name": { "type": "string", "description": "What the settings and the reading window show." },
                  "engine": { "type": "string", "enum": ["qwen-audio", "minimax", "elevenlabs"] },
                  "model": { "type": "string", "description": "e.g. qwen-audio-3.0-tts-flash, speech-2.8-turbo, eleven_flash_v2_5" },
                  "voice": { "type": "string", "description": "The provider's voice id, e.g. longanhuan_v3.6" },
                  "speed": { "type": "number", "minimum": 0.5, "maximum": 2,
                    "description": "ElevenLabs accepts 0.7–1.2 only; a value outside is read at the nearest end." },
                  "region": { "type": "string", "enum": ["cn", "intl"],
                    "description": "cn = mainland China endpoint, intl = international endpoint. Not used by ElevenLabs." }
                },
                "required": ["id", "engine"],
                "additionalProperties": true
              }
            }
          },
          "additionalProperties": true
        },

        "plugins": {
          "type": "object",
          "description": "Installed plugins' settings, keyed by plugin id. Plugins themselves are installed with `cli plugin install`, never by editing this file. Each value: { \\"enabled\\": true/false (absent = true), \\"preferences\\": { <preference id>: value } } — the non-secret preferences the plugin's manifest declares; secrets live in the keychain and are set in Settings › Plugins. Changing a plugin's preferences can change where it sends data (a server address), so read them before changing them.",
          "additionalProperties": {
            "type": "object",
            "properties": {
              "enabled": { "type": "boolean" },
              "preferences": { "type": "object" }
            },
            "additionalProperties": true
          }
        },
        "actions": {
          "type": "array",
          "description": "The actions the popup offers, in order. An action with \\"kind\\": \\"group\\" opens a second ring holding its children.",
          "items": { "$ref": "#/definitions/action" }
        }
      },
      "additionalProperties": true,

      "definitions": {
        "action": {
          "type": "object",
          "properties": {
            "schemaVersion": { "type": "integer", "description": "Format version of this action. Written by the app; leave it alone." },
            "id": { "type": "string", "description": "Stable id. Leave it alone; a new action needs a new one." },
            "title": { "type": "string", "description": "What the popup shows." },
            "iconSymbol": { "type": "string", "description": "An SF Symbol name, e.g. \\"doc.on.doc\\". Any name this Mac can draw." },
            "iconImage": { "type": "string", "description": "Your own picture instead of the symbol: a PNG, 128x128. A bare file name is looked up in the icons folder beside this file; a value with a slash is a path (~ allowed). Drawn as a template, like the symbol: only its shape is kept and it takes the theme's colours. When it sits on an opaque plate (an app-icon-style square, a shape on white), the plate's colour, read from its edge, is taken off first. The shape is fitted to about the size of a symbol. When the file cannot be read, iconSymbol is drawn." },
            "kind": {
              "type": "string",
              "enum": ["ai", "copy", "webPreview", "quickLook", "revealInFinder", "openFile", "addEvent", "qrCode", "openURL", "speak",
                       "transform", "shortcut", "script", "keystroke", "systemTranslate", "pause", "inspect", "settings", "group", "plugin"],
              "description": "What the action does. ai = send the selection to a model. openURL = open url with {text} filled in. openFile = open the selected file in the app macOS opens it with; a script that would run is shown in Finder instead; path:12 opens at that line in editors that can. addEvent = hand the appointment in the text to the calendar app, which asks before it is added. qrCode = show the selected address as a QR code. speak = read it aloud. transform = a local text operation (op). shortcut = run a Shortcut. script = run a shell command. keystroke = press one key combination (keys) in the app the text was selected in. systemTranslate = translate into targetLanguage with a translation engine, no API key or prompt: macOS's own on-device translator (macOS 15+), or Bilibili's free online one when engine is \\"bilibili\\". secondLanguage says what happens when the text is already in that language. pause = pause the popup, like the menu bar's Pause (resume from the menu bar or settings). inspect = show the selection's accessibility element and its path (a debugging aid). settings = open the app's settings window. group = hold children. plugin = run an action of an installed plugin (plugin, action). The rest act on links and paths."
            },
            "prompt": { "type": "string",
              "description": "For \\"ai\\": the instruction sent with the selection." },
            "url": { "type": "string",
              "description": "For \\"openURL\\": the address. {text} is replaced by the selection, encoded as one query value. e.g. https://www.google.com/search?q={text} or dict://{text}. {text} alone opens the selection itself, when the selection is a web address (example.com, https://example.com/page, localhost:3000); any other selection shows a message." },
            "openIn": { "type": "string", "enum": ["browser", "preview"],
              "description": "For \\"openURL\\": browser (default) or the popup's preview window. Addresses that are not web pages always open in the app that handles them." },
            "op": { "type": "string",
              "enum": ["uppercase", "lowercase", "titleCase", "sentenceCase", "camelCase", "snakeCase", "kebabCase",
                       "sortLines", "uniqueLines", "reverseLines", "joinLines", "trim", "toSimplified", "toTraditional",
                       "pinyin", "spaceCJK", "jsonPretty", "jsonMinify", "urlEncode", "urlDecode", "cleanURL", "count"],
              "description": "For \\"transform\\": which operation. count always shows its result in the popup." },
            "shortcut": { "type": "string",
              "description": "For \\"shortcut\\": the name of a Shortcut. The selection is its input; its output is the result." },
            "script": { "type": "string",
              "description": "For \\"script\\": a shell command, run by your login shell. The selection is on standard input and in $QDUO_TEXT; what it prints is the result. Times out after 10 seconds." },
            "keys": { "type": "string",
              "pattern": "^([a-zA-Z0-9]+\\\\+)*[a-zA-Z0-9]+$",
              "description": "For \\"keystroke\\": one key combination, written the way it is spoken, e.g. \\"delete\\" or \\"shift+cmd+k\\". Modifiers: ctrl, opt, shift, cmd. Keys: a-z, 0-9, f1-f20, space, return, tab, escape, delete, forwarddelete, home, end, pageup, pagedown, left, right, up, down, minus, equal, leftbracket, rightbracket, backslash, semicolon, quote, comma, period, slash, grave, keypadenter, keypad0, keypad1, keypad2, keypad3, keypad4, keypad5, keypad6, keypad7, keypad8, keypad9, keypaddecimal, keypadplus, keypadminus, keypadmultiply, keypaddivide, keypadequals, keypadclear, help. Pressed in the app the text was selected in. If that app is no longer frontmost, nothing is pressed. A modifier name written twice (\\"cmd+cmd\\", \\"ctrl+ctrl\\", \\"opt+opt\\", \\"shift+shift\\") means pressing that key twice only for popup.hotKey and ocr.hotKey. This field stays one key combination." },
            "plugin": { "type": "string",
              "description": "For \\"plugin\\": the plugin's id, as in its qduo-plugin.json, e.g. com.example.deepl. See `cli plugin list`." },
            "action": { "type": "string",
              "description": "For \\"plugin\\": the id of the action in the plugin's manifest (its actions[].id)." },
            "when": {
              "description": "When the action shows up in the popup (any kind). Absent = always; for a plugin action, absent = the manifest's own when. A condition: an object of tests (several keys = all of them), or an array (all of them). Tests: all / any (arrays), not (one condition), lang (\\"en\\", [\\"ja\\",\\"zh-Hans\\"]), script (\\"han\\"…, or {\\"of\\": […], \\"only\\": true}), is / has (url, email, phone, date, address, path, number, math, json, code), regex (a pattern, or {\\"pattern\\", \\"flags\\": \\"i\\"}), length / lines ({\\"min\\", \\"max\\"}), app (bundle ids), link (true/false), editable (true/false: whether the selection is somewhere that can be typed into), js (a function in a plugin's conditions.js; plugin actions only). A test that cannot be decided in time counts as unknown, and the action is shown.",
              "type": ["object", "array"] },
            "suggest": {
              "description": "When the action is worth recommending for a selection (any kind). Never hides the action; that is what when does. false = never recommend. An object: text (one sentence saying what the selected text is then, shown in Settings and to be read by people), rule (a condition written like when, without js; its answer is final; without one Jev is asked whether the text is what text says, such as the title of a film), examples ({\\"yes\\": [texts the rule must accept], \\"no\\": [texts it must reject]}), source (\\"ai\\" or \\"user\\": who wrote it) and madeFrom (written by the app; leave it out). Absent = the built-in condition for that kind of action, or none.",
              "type": ["object", "boolean"],
              "properties": {
                "text": { "type": "string" },
                "rule": { "type": ["object", "array"] },
                "examples": { "type": "object", "properties": {
                  "yes": { "type": "array", "items": { "type": "string" } },
                  "no": { "type": "array", "items": { "type": "string" } } } },
                "source": { "type": "string" },
                "madeFrom": { "type": "string" }
              } },
            "takes": {
              "description": "The part of the selection the action works on (any kind), when the selection is not that itself and has exactly one: with \\"url\\", \\"see https://example.com for more\\" gives the action https://example.com. when and suggest are then asked about that part too (with up to 200 characters around it), and Replace puts the result where the part was. \\"url\\", \\"email\\", \\"phone\\", \\"date\\", \\"address\\", \\"path\\" (a file or folder that is there), \\"json\\"; or {\\"regex\\": a pattern, or {\\"pattern\\", \\"flags\\": \\"i\\"}}: what it finds suits the action without further conditions, and with a group in it the part is the first group; or \\"selection\\" for always all of it. Absent = what the action's kind or plugin says: an address for opening {text} and webPreview, an email for mailto:{text}, the number for known parcel and flight sites, a path for quickLook, revealInFinder and openFile, JSON for jsonPretty and jsonMinify, otherwise the whole selection.",
              "type": ["string", "object"] },
            "output": { "type": "string", "enum": ["panel", "compare", "replace", "append", "copy"],
              "description": "For ai, transform, shortcut, script, systemTranslate and plugin: where the result goes. panel (default) shows it in the popup, which offers a Replace button; compare shows the selection above the result with the changes marked, then Replace; replace puts it in place of the selection; append puts it after the selection; copy puts it on the clipboard." },
            "targetLanguage": { "type": "string",
              "description": "For \\"systemTranslate\\": the language to translate into, as macOS names it, e.g. \\"zh\\" (Simplified Chinese), \\"zh-TW\\" (Traditional Chinese), \\"en\\", \\"en-GB\\", \\"ja\\", \\"fr\\"." },
            "secondLanguage": { "type": "string",
              "description": "For \\"systemTranslate\\": what to do when the text is already in targetLanguage. Written the same way as targetLanguage. Absent = follow the system's second preferred language. \\"none\\" = do not translate, and show the message that the text is already in that language. Any other value = translate into that language." },
            "engine": { "type": "string", "pattern": "^(bilibili|plugin:[^/]+/[^/]+)$",
              "description": "For \\"systemTranslate\\": which translator. Absent = macOS's own on-device translator (macOS 15+). \\"bilibili\\" = Bilibili's free online Index-Translate: no key, any macOS, the text is sent to Bilibili; it falls back to macOS's translator when the service fails. \\"plugin:<plugin id>/<translator id>\\" = a translator of an installed plugin (its manifest's translators[]), e.g. \\"plugin:com.example.deepl/deepl\\"; QDuo still decides the languages, and a failure is shown without trying another engine." },
            "reader": { "type": "string",
              "description": "For \\"speak\\": the id of the reader (see speech.readers, or \\"system\\"). Absent = speech.defaultReader." },
            "modelOverride": {
              "type": "object",
              "description": "Use a different model for THIS action only. All three keys are needed: without one of them the override is ignored and the default model is used.",
              "properties": {
                "provider": { "type": "string", "description": "A models.provider value." },
                "model": { "type": "string", "description": "Model id, as the provider spells it." },
                "reasoningEffort": { "type": "string", "description": "Thinking value, as for models.thinking. \\"\\" = the model's default." }
              },
              "required": ["provider", "model", "reasoningEffort"],
              "additionalProperties": true
            },
            "urlName": { "type": "string", "pattern": "^[a-z0-9][a-z0-9_-]{0,39}$", "description": "Lets other apps run this action by opening qduo://run/<urlName>?text=<percent-encoded text>. Absent = this action cannot be run from a URL, which is the default for every action. Any app, and a link on a web page, can open such a URL, so turn it on only for actions that are safe to run on text you did not choose. Must be unique." },
            "group": { "type": "boolean", "description": "true = this action is a group even though it has no children yet, so actions can be dragged into it in Settings. Not needed for \\"kind\\": \\"group\\" or once it has children." },
            "children": {
              "type": "array",
              "description": "The actions inside a group. An action of any kind that has children is a group: pointing at it unfolds them, clicking it runs it. \\"kind\\": \\"group\\" is a group that runs nothing.",
              "items": { "$ref": "#/definitions/action" }
            }
          },
          "required": ["id", "title", "kind"],
          "additionalProperties": true
        }
      }
    }
    """
}
