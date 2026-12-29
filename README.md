# Cairn

A native Mac app for collecting, reading and citing papers. An alternative to Zotero, and a sibling of
[Tarn](https://github.com/sebastiaan-dev/anki): local first, keyboard driven, and quiet.

- **Add** papers by link, DOI, arXiv id or title, or drop PDFs in and Cairn finds out what they are.
- **Get the PDF** where it's free: arXiv, VLDB, CIDR, repositories and authors' pages. If a site only lets browsers in, Cairn takes you there.
- **Save from your browser** with one press: the paper you're looking at, with its PDF, also where you're logged in.
- **Read** in the app, highlight in five colours, comment, and keep Markdown notes with formulas.
- **Export** a PDF with your highlights and comments in it, for other people and other apps.
- **Follow references**: click a citation in a PDF to see which paper it is, and add it. Each paper lists what it cites and what cites it.
- **Merge duplicates**, such as a preprint and what was published. Notes, highlights, PDFs and tags of both are kept.
- **Search** titles, authors, notes, highlights and the text inside every PDF.
- **Cite** in any CSL style, copy BibTeX, or keep a `.bib` file up to date for LaTeX.
- **Import** from Zotero (papers, PDFs, collections, tags, notes, highlights), BibTeX and RIS. Zotero's own files are only read.

OpenAlex allows about a hundred searches a day for everyone on your network, and about a thousand with a free key of your own.
You can add one in Cairn's settings. It's kept in a file only you can read, and stays out of Cairn's backups.

Everything stays in `~/Library/Application Support/Cairn`, with a backup for each day something changed.
PDFs are never modified: highlights live in the library.

## Building

Needs macOS 26 and Xcode or the Command Line Tools.

```sh
mac/build.sh          # builds mac/build/Cairn.app
mac/test.sh           # runs the tests
CAIRN_ZOTERO=~/Zotero CAIRN_LOOKUP=20 mac/test.sh --filter RealLibrary   # checks against your own Zotero library
CAIRN_DATA=/tmp/try mac/build/Cairn.app/Contents/MacOS/Cairn             # runs with a library of its own
```

## The browser button

Cairn's settings have a Browser page that sets up Zen, Firefox, Chrome and browsers like it. The button in `browser/` is the
same for all of them. It hands the page to Cairn and fetches the PDF, and Cairn decides which paper it is.

The browser starts `cairn-bridge` from inside the app, which passes messages on to a socket in Cairn's folder and opens Cairn
if needed. No port is opened, and browsers only let this one extension use it.

Firefox only keeps extensions that Mozilla has signed, and Zen does unless told otherwise. Signing is free and doesn't publish it.
With [keys from Mozilla](https://addons.mozilla.org/developers/addon/api/key/):

```sh
npx web-ext sign --source-dir "mac/build/Cairn.app/Contents/Resources/Browser/Cairn Button" --channel unlisted --api-key … --api-secret …
```

## Finding your way

`mac/Sources/CairnCore` holds the library, lookups, import and citations, without any interface.
`mac/Sources/Cairn` is the app, `mac/Sources/CairnBridge` its line to the browser. `mac/art.py` paints the pictures.

## Made with

Citations are written by [citeproc-js](https://github.com/Juris-M/citeproc-js) by Frank Bennett (CPAL or AGPL), in styles from
the [Citation Style Language](https://citationstyles.org) project (CC BY-SA 3.0). The typeface is Figtree (OFL).
Paper details come from Crossref, DataCite, arXiv, Semantic Scholar and OpenAlex.
