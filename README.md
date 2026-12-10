# Notrail

Notrail is a native notes app for Mac, iPhone, and iPad. Write in a visual editor or switch to the Markdown behind the same note. Your library stays on your device, so you can keep writing offline.

![A weekend plan in the Mac editor with a checklist, an itinerary, and a quote](docs/images/readme/mac-editor.png)

## Write in Markdown or rich text

Keep text, tables, and images together in the visual editor. Choose `</>` whenever you want to edit the Markdown directly. You can import existing Markdown files. In the note’s **…** menu, choose **Export as Markdown** to keep editing elsewhere, or **Export as PDF** to share a paginated copy with images and drawings.

![The same weekend plan in Markdown, with its headings, checklist, and blockquote visible](docs/images/readme/mac-markdown.png)

## Capture a thought or give a voice command

Record a thought from the note list. Notrail saves the audio alongside the transcript, so you can listen back while editing. You can also tell Notrail where something belongs. Say “Add to my Coastal weekend note that the last ferry leaves at six” to append a detail, or “Add a task to book the ferry in the Backlog column of my Trip planning board.” If two notes or boards match, Notrail asks which one you mean.

For offline transcription, choose **On Device** in **Voice Notes** settings and download your language pack. Voice commands can also run locally when Apple’s on-device language model supports your device and language. To use OpenAI, add your own API key. With a key configured, Notrail uses OpenAI to interpret commands. You can choose separately whether to transcribe the audio on device or with OpenAI.

<img src="docs/images/readme/mac-voice-note.png" width="634" alt="A Mac voice note with its transcript and the original recording ready to play">

## Work with your notes through MCP

The Mac app includes a local Model Context Protocol (MCP) server. Connect it to Codex or Claude and ask, “Find my Coastal weekend note and summarize the plan for Saturday.” The assistant can search your library and read the Markdown of unprotected notes. With write access enabled, you can also ask it to save that summary as a new note or update an existing draft.

Ask for tomorrow’s itinerary in a trip or for the details of a reservation. With write access enabled, the assistant can also create trips, add plans, and update checklists and bookings.

Open **Settings → Notrail MCP → Connect…** to register with an installed Codex or Claude Code CLI, open the Claude Desktop extension installer, or copy a configuration for another MCP client. After setup, copy the example prompt from the same section.

Write access is off by default. Turn on **Allow Write Access** in Notrail to let clients edit unprotected notes and manage folders on this Mac. Turning it off blocks new writes in running sessions. If your client caches the tool list, reconnect it after enabling writes. Claude Desktop installations that still use an older copy of the server need the extension from the updated Notrail app.

## Sketch and mark up images

Draw a diagram between paragraphs, circle a detail in a photo, or place an arrow on a screenshot. Sketches and annotations stay editable in the note. When you want to share an annotated image, export it as a PNG. The original image stays available in the note.

## Save a web article as an editable note

In Safari, share the whole page with **Notrail** and choose **Article** to preview it. Notrail turns the article into an editable note with headings, lists, quotes, and a link back to the original page. Images that load are stored in the note with their captions, so you can read and annotate the article offline.

If Notrail is missing from the Mac Share menu, open **Edit Extensions… → Sharing** and make sure **Notrail** is enabled.

## Pick up a note on another device

Turn on **iCloud Sync** in Notrail’s settings on each device signed in to the same Apple Account. Your notes and their attachments sync together, so a photo you add on iPhone is there when you open the note on Mac. Edits you make offline sync when you reconnect.

## Read from your notes during a talk

Open **Speech Mode** on Mac or **Present** on iPhone or iPad to turn your note into a full-screen teleprompter. The current paragraph stays highlighted so you can look up at the audience and find your place again. Adjust the text size and set auto-scroll to your speaking pace.

![An iPad in Speech Mode with a paragraph highlighted and the reading controls open](docs/images/readme/speech-mode.png)

## Availability

**Mac** · Notrail runs on Apple silicon Macs with macOS 26 or later. Download the [latest Mac release](https://github.com/liquorice-head/notrail-app/releases/latest), unzip it, and move Notrail to Applications. Notrail checks GitHub for signed updates. You can also choose **Settings → Updates → Check for Updates…**.

**iPhone and iPad** · You can build Notrail from source today. A public App Store release is coming soon.

### Run from source

1. Open `NotesApp.xcodeproj` in Xcode 26 or later.
2. Select the **NotesPrototype** scheme and choose an iPhone or iPad simulator running iOS or iPadOS 26 or later.
3. Press **⌘R** to build and run.

<details>
<summary>Running on your own iPhone or iPad</summary>

Select your development team and set unique bundle identifiers for the `NotesPrototype`, `ShareExtension`, and `QuickControls` targets. Configure a shared App Group for the app and Share Extension. To use iCloud sync, enable CloudKit and Push Notifications for the app and select your team’s iCloud container. Update the App Group and container identifiers in the entitlements and source to match.

</details>
