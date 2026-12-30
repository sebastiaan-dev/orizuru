# Orizuru

[![Tests](https://github.com/sebastiaan-dev/orizuru/actions/workflows/tests.yml/badge.svg)](https://github.com/sebastiaan-dev/orizuru/actions/workflows/tests.yml)

A native Mac app for collecting, reading and citing papers. A modern alternative to Zotero: local first, keyboard driven, and quiet.

An *orizuru* (折り鶴) is a folded paper crane.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/reading-dark.webp">
  <img src="docs/reading-light.webp" alt="Orizuru's first page: someone on a rock against a blue sky, reading, next to the paper you left off in. Below it are papers you added and passages you highlighted lately.">
</picture>

<table>
  <tr>
    <td width="50%"><img src="docs/pdf.webp" alt="A PDF with highlights in four colours. A card over the text shows which paper citation 81 is, and that it's in the library."></td>
    <td width="50%"><img src="docs/paper.webp" alt="A paper's page with its abstract, notes with a formula, and the papers it cites."></td>
  </tr>
  <tr>
    <td align="center">Click a citation to see which paper it is</td>
    <td align="center">Everything about a paper, and what it cites</td>
  </tr>
</table>

It's an early version, for macOS 26. There's no download yet, but [building it](#building) takes one command.

## What it does

- **Add** papers by link, DOI, arXiv id or title, or drop PDFs in and Orizuru finds out what they are.
- **Get the PDF** where it's free: arXiv, VLDB, CIDR, repositories and authors' pages. If a site only lets browsers in, Orizuru takes you there.
- **Save from your browser** with one press: the paper you're looking at, with its PDF, also where you're logged in.
- **Read** in the app, highlight in five colours, comment, and keep Markdown notes with formulas.
- **Export** a PDF with your highlights and comments in it, for other people and other apps.
- **Follow references**: click a citation in a PDF to see which paper it is, and add it. Each paper lists what it cites and what cites it.
- **Merge duplicates**, such as a preprint and what was published. Notes, highlights, PDFs and tags of both are kept.
- **Search** titles, authors, notes, highlights and the text inside every PDF.
- **Cite** in any CSL style, copy BibTeX, or keep a `.bib` file up to date for LaTeX.
- **Import** from Zotero (papers, PDFs, collections, tags, notes, highlights), BibTeX and RIS. Zotero's own files are only read.

OpenAlex allows about a hundred searches a day for everyone on your network, and about a thousand with a free key of your own.
You can add one in Orizuru's settings. It's kept in a file only you can read, and stays out of Orizuru's backups.

Everything stays in `~/Library/Application Support/Orizuru`, with a backup for each day something changed.
PDFs are never modified: highlights live in the library.

## Building

Needs macOS 26 and Xcode or the Command Line Tools.

```sh
mac/build.sh          # builds mac/build/Orizuru.app
mac/test.sh           # tests the library, lookups and citations
mac/test.sh ui        # uses the app itself, in a window behind yours
ORIZURU_ZOTERO=~/Zotero ORIZURU_LOOKUP=20 mac/test.sh --filter RealLibrary   # checks against your own Zotero library
ORIZURU_DATA=/tmp/try mac/build/Orizuru.app/Contents/MacOS/Orizuru             # runs with a library of its own
```

## Tests

GitHub runs these for every push:

- `mac/test.sh` tests everything without an interface. `ORIZURU_ONLINE=1` also asks the real services, which GitHub doesn't.
- `mac/test.sh ui` clicks and types in the app: adding, reading, marking, following, merging, searching. It never touches your
  library, settings, mouse or keyboard, and gets saved answers instead of the internet. Pictures of what failed are in `mac/build/ui`.
- `node browser/test.mjs chrome`, or `firefox`, presses the browser button in the real browser. Run `mac/build.sh test` first.

## The browser button

Orizuru's settings have a Browser page that sets up Zen, Firefox, Chrome and browsers like it. The button in `browser/` is the
same for all of them. It hands the page to Orizuru and fetches the PDF, and Orizuru decides which paper it is.

The browser starts `orizuru-bridge` from inside the app, which passes messages on to a socket in Orizuru's folder and opens Orizuru
if needed. No port is opened, and browsers only let this one extension use it.

Firefox only keeps extensions that Mozilla has signed, and Zen does unless told otherwise. Signing is free and doesn't publish it.
With [keys from Mozilla](https://addons.mozilla.org/developers/addon/api/key/):

```sh
npx web-ext sign --source-dir "mac/build/Orizuru.app/Contents/Resources/Browser/Orizuru Button" --channel unlisted --api-key … --api-secret …
```

## Finding your way

`mac/Sources/OrizuruCore` holds the library, lookups, import and citations, without any interface.
`mac/Sources/Orizuru` is the app, `mac/Sources/OrizuruBridge` its line to the browser. `mac/art.py` makes the pictures.

## Made with

The pictures of the sky and the icon are made with AI: [Z-Image-Turbo](https://huggingface.co/Tongyi-MAI/Z-Image-Turbo) (Apache 2.0),
running on a Mac. `mac/art.py` has the words they were made from.

Citations are written by [citeproc-js](https://github.com/Juris-M/citeproc-js) by Frank Bennett (CPAL or AGPL), in styles from
the [Citation Style Language](https://citationstyles.org) project (CC BY-SA 3.0). The typeface is Figtree (OFL).
The papers shown up close in the screenshots are [Bullion](https://arxiv.org/abs/2404.08901) by Liao et al. and
[Mamba](https://arxiv.org/abs/2312.00752) by Gu and Dao, both CC BY 4.0.
Paper details come from Crossref, DataCite, arXiv, Semantic Scholar and OpenAlex.

## Licence

Copyright © 2026 Sebastiaan Gerritsen. Free software under the [GNU Affero General Public License](LICENSE), version 3 or, if
you prefer, any later version. You may use, change and share it, as long as what you share stays under the same licence, with
its source. What's listed above keeps its own licence.
