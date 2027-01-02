# SheetSlim Help

[RU](ru.md) · **EN**

This help describes version 1.6. What changed from version to version is in the [changelog](../../CHANGELOG.md).

- [What the app does](#what-the-app-does)
- [Installation and first launch](#installation-and-first-launch)
- [Simple view](#simple-view)
- [Several workbooks at once](#several-workbooks-at-once)
- [Analyzing a workbook](#analyzing-a-workbook)
- [Problems](#problems)
- [Repairing a workbook](#repairing-a-workbook)
- [Styles](#styles)
- [A workbook from Google Sheets](#a-workbook-from-google-sheets)
- [Comparing two versions](#comparing-two-versions)
- [Optimization in the advanced view](#optimization-in-the-advanced-view)
- [Confirmations](#confirmations)
- [Operations](#operations)
- [Special cases](#special-cases)
- [Checking the copy, and refusals](#checking-the-copy-and-refusals)
- [What saved reports contain](#what-saved-reports-contain)
- [The panel in Excel](#the-panel-in-excel)
- [The xlopt command line](#the-xlopt-command-line)
- [Updates](#updates)
- [Questions and problems](#questions-and-problems)

## What the app does

SheetSlim shows what takes up space in an Excel workbook and writes a smaller copy with the changes you choose. The
values, formulas and look of the sheets stay the same in the copy. If the check finds a difference, the copy is not saved.

If Excel may not open the workbook and the cause can be fixed, the app repairs a copy. Then only what you ticked changes in
it, see [Repairing a workbook](#repairing-a-workbook). In the same way it adapts a workbook downloaded from Google
Sheets for Excel, see [A workbook from Google Sheets](#a-workbook-from-google-sheets).

It also compares two versions of a workbook, see [Comparing two versions](#comparing-two-versions). Short answers to common
questions are in the app itself: the menu “Help” → “SheetSlim Help” (⌘?).

There is also a panel inside Excel, for Mac and Windows. Unlike the app, it changes the open workbook, see [The panel in
Excel](#the-panel-in-excel). Everything else in this help is about the app.

What the app never does:

- it never changes the original file: it is opened only for reading, and the result is always a new file;
- it never sends data: it does not go online itself, and only on your command opens in the browser the
  releases page, this help and the page for reporting problems;
- it never runs macros or opens the addresses of external images and links;
- it never performs medium-risk operations without your confirmation;
- it never fixes anything in the workbook that you did not tick.

What it cannot do:

- remove sheets, images, table and slicer styles or the formats of rules. The analysis shows them, but they stay in the copy.
  Of the styles, only cell styles are removed, see [Styles](#styles);
- repair every workbook that Excel does not open. The app fixes the causes it knows and only names some of them, see
  [Repairing a workbook](#repairing-a-workbook). Errors such as `#REF!` in formulas are only shown too;
- remove names and external links that the workbook uses;
- reduce the resolution or quality of images;
- promise that the workbook will open or calculate faster: we have not measured this. The one thing measured: the more
  unneeded cell styles there are, the longer Excel takes to save the workbook;
- check the copy in Excel for you. The “Open in Excel” button on the result screen only opens it; look at the copy before you
  replace the original with it. Excel opens a template as a new workbook.

| Format | What is available |
| --- | --- |
| .xlsx, .xlsm, .xltx, .xltm | analysis, all operations, repair and adaptation. Strict files: no repair or adaptation |
| .xlsb | analysis without the content of sheets; recompression, service records of the calculation order, thumbnail |
| .xlam (add-in) | analysis only |
| .xls (Excel 97–2003) | not supported: save the workbook as .xlsx in Excel |
| with a password to open | not supported: remove the password in Excel |

## Installation and first launch

You need a Mac with Apple silicon (M1 or newer) and macOS 15 or newer.

1. Download `SheetSlim-<version>-macos-arm64.zip` from the
   [Releases](https://github.com/qhv7jb7n7v-design/sheetslim/releases) page and unpack it.
2. Move `SheetSlim.app` to the Applications folder.
3. Open the app. macOS warns that it cannot check it. Click “Done”, **not** “Move to Trash”.
4. Open “System Settings → Privacy & Security”, find the message about SheetSlim and click “Open Anyway”. Confirm
   with your password or Touch ID and click “Open Anyway” once more.

The warning appears because the app does not have a paid Apple signature. You need to allow it only once. To make sure
that the archive was downloaded intact, compare it with `SHA256SUMS`: the
[README](../../README.md#checking-the-checksum) explains how.

If the app does not open:

- **There is no “Open Anyway” button.** macOS shows it for about an hour after you try to open the app. Open the app
  once more, click “Done” and go back to “Privacy & Security”.
- **There is still no button, and it is a work Mac.** An administrator may have closed these settings. Ask them.
- **macOS says that the app is damaged.** Do not work around this message. Delete the file, download the archive again
  from the Releases page and compare the checksum.

## Simple view

At the first launch the app opens in the simple view. It leads you through steps: **Workbook → Findings → Permissions →
Copy**. If there is nothing to ask about, there is no “Permissions” step. If Excel may not open the workbook, the step
“Repair” takes the place of “Findings”, see [Repairing a workbook](#repairing-a-workbook). The main button is at the
bottom right, and Enter presses it. Esc goes “Back”, and during the analysis and the writing it cancels. A line at the
bottom of the screen says that the original file is not changed.

### Four steps

1. **Workbook.** Drag a workbook onto the window or click “Choose…”. The app looks at what takes up space. This usually
   takes a few seconds. “Cancel” returns to this step. You can also give
   [several workbooks or a folder](#several-workbooks-at-once).
2. **Findings.** How much the workbook weighs now and how much the copy will weigh, what the app removes and what stays
   the same. The details are under “What exactly we remove”. If the workbook has problems, they are listed under
   “Problems found: …”: “For you to check” is what stays in the copy, with advice or with the reason why the app leaves
   it alone; “We take care of these” is what the copy will not have. While it says “≈ …, refining…”, the size is still
   being calculated; you can click “Next” already. If something could not be worked out, a yellow line says what: the
   app does not offer it.
3. **Permissions.** Questions about what may be removed only with your consent. No checkbox is ticked in advance, and you
   may tick nothing; in a signed workbook the line under the heading says: “The first line is required, the rest is up to
   you.” If there is nothing to save without a tick, the app says: “There is nothing to save yet: tick what
   else to remove.” If there is no point in ticking anything: “There is nothing to save: this does not make the workbook
   smaller.” The button “Save the Copy…” opens the window where you choose the place. If there is no such step,
   the button on “Findings” has this name.
4. **Copy.** The app suggests the name “Book (optimized).xlsx” and the folder of the original file, then writes the copy
   and compares it with the original workbook. “Cancel” stops the writing and returns to the previous step. Open the
   finished copy with “Open in Excel” or find it with “Show in Finder”. “Another workbook” starts again. The app did not
   open the copy in Excel: look at the main sheets before you replace the original with it.

### Other ways to open a workbook

- **From Finder.** Open the workbook with “Open With” or drag it onto the SheetSlim icon in the Dock. If the window
  already has work in it (ticks, a comparison, a repair or a finished result), the app opens the workbook in another
  window, and what you began stays where it is. Several files opened at once come as [one
  batch](#several-workbooks-at-once).
- **“File → Open Recent”.** macOS keeps this list; its item “Clear Menu” empties it.

If you drag a workbook onto the window itself or click “Choose…”, it takes the place of what is in that window. If there
is a repaired copy that you have not saved, the app asks first, see [Repairing a workbook](#repairing-a-workbook).

### What the app does by itself

It carries out the low-risk [operations](#operations) without asking: those that are selected in advance in the advanced
view. Removing empty cells past the data is one of them (in workbooks with macros the app asks about it). **If the
workbook has a blank form that is still to be filled in**, deselect this operation in the advanced view, see [Blank
forms and templates](#blank-forms-and-templates).

### What it asks about

A checkbox with the consequence in the same line is your consent: there is no second confirmation window. The consent is
not remembered, the question is asked again next time. Usually the app asks a question if the
gain is 100 KB or more, or 1% of the file or more (but not less than 10 KB). About names and links, and when a question
helps to open the workbook or removes 1,000 unneeded styles or more, it asks even for a smaller gain. The question about
rules is asked only if at least 100 of them would go.

| Question | When to leave it off |
| --- | --- |
| “Reset the format of empty rows and columns past the data”. The sheet will look the same | If you will add data below or to the right: you will have to set the format there again, and 00123 may turn into 123 |
| “Remove unused names” (and links to other workbooks). These are cell names that the workbook itself does not use | If another workbook, a Word document or a query refers to them: it will show an error |
| “Remove unused names that still work”. They often come with sheets copied from old workbooks | If you use these names yourself, or if another workbook, a Word document or a query refers to them. Hidden names may keep the settings of add-ins |
| The question about sheets without data: empty cells that show nothing are removed | If there are blank forms to fill in among them: the format of the empty cells will be lost, and 00123 may turn into 123 |
| The question about merging identical cell styles. Cells will look the same | If you plan to change these styles separately: an edit will change all their cells at once |
| “Merge identical conditional formatting rules”. Cells will look the same | If you plan to change colors in separate areas: they will share one rule |
| “Reset printer settings on sheets”. Paper, orientation and margins stay | If you print from a special tray or on both sides: you will have to set that again. We have not tested printing |
| “Clean sheets and styles” (in workbooks with macros). Unneeded empty cells are removed: a macro that looks for the last row, or reads the format of empty cells, may work differently. Styles that the workbook does not use are removed: a macro that refers to one of them by name will stop with an error | If you cannot check the macros on the copy |

Under a question about names there is a line “Show the names: …”, “Show the links: …” or one with both: click it to see
what exactly will go from the workbook.

A question may carry extra sentences: about macros, Power Query queries, ActiveX buttons and fields, formulas, or that the
macros could not be read. Read them before you tick. If you chose only a part of what the question is about in the
advanced view, it speaks only of what you chose. A checkbox is turned off if the exact calculation showed that it does not
make the workbook smaller.

Everything else is not turned into a question. A signed workbook also needs your consent to lose the signature, see
[Signed workbooks](#signed-workbooks).

### What it does not do

In the simple view the app does not offer to remove the service records of the calculation order in a workbook with
iterative calculation. You can do this in the advanced view. If there is something to gain there, the “Permissions” step
says under “Details”: “Up to … more can be removed in the advanced view.”

### Simple and advanced view

The advanced view is the sections of the report in the sidebar and the list of operations with cards. The switch “Simple |
Advanced” is in the window toolbar. The same two items are in the “View” menu: ⌘1 for simple, ⌘2 for advanced. The app
remembers which view you chose.

- The selection of operations is shared: switching does not change it. When you return to the simple view, you are on the
  same step; if the “Permissions” step is no longer needed, on “Findings”.
- What you ticked in the advanced view and the simple view does not ask about is shown on the “Permissions” step under
  “Chosen by you in the advanced view”. You can untick it there.
- Consents given in the simple view are not carried over to the advanced view: there the
  [confirmation window](#confirmations) opens before saving.

## Several workbooks at once

You can make many workbooks smaller in one go: the app first looks at all of them, then asks common questions and writes
the copies. The original workbooks are not changed.

### How to give the workbooks

- Drop several files, a folder, or both onto the window.
- Or click “Choose…” (⌘O) and select them there.
- Or select several workbooks in Finder and open them in SheetSlim with “Open With”. They come as one batch. If the
  window already has other work in it, the batch opens in a new window.

From a folder the app takes the Excel workbooks that lie directly in it. It does not look into folders inside, it only
says how many there are: open their workbooks separately. It skips hidden and service files. A single file opens in the
usual [simple view](#simple-view).

### Four steps

1. **Workbooks.** “Checking workbooks: …”, two at a time. “Cancel” returns to the empty window.
2. **Findings.** The screen says how many workbooks the app received, how many can be made smaller, how many need
   your attention and how many are already compact. Below are what the app will remove and the workbooks with
   checkboxes, the heaviest first. Clear the tick of the workbooks that should be left alone. Workbooks with
   “(optimized)”, “(оптимизировано)” or “(fixed)” in the name look like finished copies and are not ticked. Above the
   list is the section [“Need your attention”](#workbooks-that-need-your-attention), below it “Already compact: …”:
   click that line to see the names.
3. **Permissions.** One answer for all the ticked workbooks. The questions are the same as [for one
   workbook](#what-it-asks-about). Under a question you see how many workbooks have it, and “Show the workbooks” lists
   them. If the question is about names, “Show the names: …” under each workbook opens the names and links themselves,
   with a search. Each workbook gets only what was asked about it. Nothing is ticked in advance. If there is nothing to
   ask, there is no such step.
4. **Copies.** Click “Save Copies…” and choose a place. The app creates a new folder there, for example “Optimized
   2026-12-27 10.45”, and saves the copies into it. The copies are named as for one workbook. If two names are the same,
   the second gets a number. Existing files are not replaced.

**The sizes are exact, not approximate.** The app packs every workbook beforehand without writing anything, so “before”
and “after” appear one by one. While it counts, the line “Working out the exact size: 1 of 3” stands in place of the
total. You do not have to wait: “Next” and “Save Copies…” work earlier too. After a new tick the sizes are counted
again. If the size of a workbook could not be worked out, the app says so and leaves it out of the sum. If a copy would
not be smaller, the app says so next to the workbook and does not save a copy.

Before writing, each workbook is opened again. If it has changed since the check, no copy is saved. A copy is the same as
the one you would get if you opened that workbook by itself in the simple view and ticked the same.

### Workbooks that need your attention

“Need your attention” lists what the batch cannot handle. The reason is next to each file.

- **Workbooks that Excel may not open.** The app will show the cause and what it can [repair](#repairing-a-workbook) or
  [adapt](#a-workbook-from-google-sheets).
- **Workbooks for which no plan could be made,** workbooks that can only be inspected, add-ins and files with the wrong
  extension.
- **Files that the app does not work with:** the old .xls format, a workbook with a password, a damaged file, a file
  that is not an Excel workbook.

The first two kinds have the button “Open in New Window”: you can deal with such a workbook there, and the batch stays
where it is. The other workbooks of the batch do not wait for it. The section stays on the screen after the copies
are written.

`.xlsb` workbooks are only compressed.

Signed workbooks are written only if you tick “Save copies of signed workbooks without a valid signature”. Without the
tick the other copies are saved as usual.

### Cancel and the result

During the writing, “Cancel” stops the work. Finished copies stay in the folder, unfinished ones are removed, the other
workbooks remain not started. If the disk runs out of space or the folder disappears, the writing stops too, and the
screen says what to do. An error in one workbook does not stop the others.

At the end you see how many copies of how many were saved, the name of the folder, the sizes before and after, and what
was removed from the workbooks. Below are the lists: “Not saved” with reasons, “Need your attention”, “Signed, not saved
without your consent”, “Nothing to remove without your permission”, “Not started”, “Already compact”, “Not ticked”,
“Saved copies”. A workbook goes to “Already compact” and gets no copy if the copy would not be smaller. “Show in Finder”
opens the folder, “Other Workbooks” starts over. If some copies have macros, run their main macros and compare the
results.

### Limits

- Folders inside folders are not looked into.
- The app does not check whether the workbooks refer to each other. When you remove names, remember that another workbook
  may rely on them.
- Workbooks are only made smaller. There is no repair and no adaptation of workbooks from Google Sheets here: click
  “Open in New Window” next to such a workbook.
- There is no advanced view and no saving of reports: to get a report, open the workbook by itself.

## Analyzing a workbook

This section and the following ones about the report and the operations describe the advanced view (⌘2).

Drop a workbook on the window or click “Choose…” (⌘O). The analysis writes nothing. Esc cancels it.
The sections of the report are listed in the sidebar.

**Overview** — whether the file can be worked with and roughly how much smaller it can be. The button “Optimize the
Workbook…” leads to the operations. There is no line about the gain if it is below 1%, and no button if there is nothing
to offer. “This workbook can only be inspected” means that a copy cannot be written; the reason is given there too. If
Excel may not open the workbook, a warning with the button “Show Problems” says so.

**Optimization** — the operations that can be carried out, see
[Optimization in the advanced view](#optimization-in-the-advanced-view).

**Weight Map** — what takes up space. An Excel file is an archive of parts: sheets, images, styles and so on.

- “Weight” — how much the part takes in the file, with the service records of the archive. This is the number that
  affects the size.
- “Compressed” — the same without the service records.
- “Uncompressed” — how much data it holds once unpacked. Sheets compress a lot, images hardly at all.
- “Share of file” — the contribution of a category to the total size. Start with the largest shares.
- “Unused” — nothing refers to the part. The app does not remove such parts.

**Structure** — sheets, hidden ones too, tables, PivotTables, charts, defined names, macros, external links, styles.

**Images** — sizes, exact duplicates and external images.

**Styles** — how many formats and styles the workbook has, how many are unused, how much space the style table takes.

**Problems** — what deserves your attention, see [Problems](#problems).

To save a report, choose “File → Export Report”:

- **PDF** (⇧⌘E) — to read and print. Its text can be selected and searched, and the app puts no links to click in it;
- **Markdown** — the same text for editors and systems that understand it;
- **JSON** — for other programs.

A very long report does not go into the PDF whole: the limit is 20,000 lines or about 6 MB of text. Then its beginning
and its end say how many lines are missing. The Markdown and the JSON have all of it. A report contains the names of the
file and the sheets: before you send it to anyone, see [what saved reports contain](#what-saved-reports-contain).

## Problems

The section gathers what deserves attention, by topic: “The workbook may not open”, formulas, compatibility, links,
names, styles, formatting, sheets, file. Cases of one kind are one line. Under the name of a problem there usually are:

- errors and warnings have “What it can lead to”, notes have “Why it matters”;
- “What to do”;
- “Can be fixed by”, if one of the operations does that. Without this line the optimization does not fix it. The causes that
  may keep Excel from opening the workbook are fixed by the [repair](#repairing-a-workbook), and Google formulas by the
  [adaptation](#a-workbook-from-google-sheets); their buttons are under them;
- “Details”: the code, the module and the addresses.

Levels: **error** — something in the file is broken or cannot be read; **warning** — a possible problem or a cause of extra
weight; **note** — good to know. Everything else the analysis noticed is folded into “Notes” below the section.

### “The workbook may not open in Excel”

It means that the workbook has something because of which Excel usually does not open a file or offers to repair it. The
app knows several dozen such reasons. For example: a sheet name or a text in a cell is too long, two merged areas
overlap, a filter or a frozen area is written wrongly, a sheet is missing from the file. Besides these there are
references to links and table columns that the workbook does not have, and Google Sheets formulas that Excel does not
accept. This is a warning, not a verdict: first try to open the original workbook.

- **It opens** — it does not need a repair. But to make such a workbook smaller in the app you still have to repair or
  adapt it first.
- **It does not open** — click “Repair the Workbook” or “Adapt for Excel”, see
  [Repairing a workbook](#repairing-a-workbook) and [A workbook from Google Sheets](#a-workbook-from-google-sheets).
  If it cannot be corrected, do what is written under the cause: for example, correct the named place in the program
  that made the workbook, take a backup copy, or correct the formulas in the Google spreadsheet and download it again.

The command `xlopt optimize` does not repair the workbook: it warns you before it writes, and the copy behaves like the
original workbook. Names are the exception: if the cause is in a name that nothing uses, the
[removal of unused names](#removal-of-unused-defined-names) may clear it. Check such a copy in Excel.

The app does not know every cause: no warning does not mean that the workbook is sure to open. `.xlsb` workbooks are
checked only in part.

### Errors in formulas

The app only shows formulas with errors: references to deleted cells, names that have lost their reference, references to
links the workbook does not have, errors saved in cells. Formulas of `.xlsb` workbooks are not checked.

## Repairing a workbook

If the app has found something in a workbook that may keep Excel from opening it, it offers to repair a copy. The original
file is not changed. The repair works for .xlsx, .xlsm, .xltx and .xltm; the app does not repair .xlsb workbooks and files
in the strict Open XML format (Strict).

### How to repair

1. **Workbook.** Open the file. If there is a cause, the next screen is called “Excel may not open this workbook” and lists
   what is in the way. In the advanced view, click “Repair the Workbook” in the “Problems” or “Optimization” section.
   If the workbook cannot be repaired, the button there is “Show the Reason”.
2. **Repair.** Under the heading “What we will fix” there are checkboxes. One is for all the fixes that do not change
   the data, formulas or look of the sheets, and there is one for each kind of noticeable change. The text under a
   checkbox says what will change and what to check in the copy, and “Show the changes” opens a list: the place, what is
   there, what will be, what is lost. Nothing is ticked in advance.
3. Tick every line and click “Repair the Workbook”. **Every line has to be ticked:** one cause left may keep Excel from
   opening the workbook. Until then the button is not available, and the line at the bottom says “Changes left to agree
   to: …”. If you do not agree with a fix, correct that place in the program that made the workbook and open the file
   here again.
4. **Permissions.** The repaired workbook can be made smaller at once: the app asks what else to remove, as in the
   [simple view](#simple-view). You do not have to tick anything. If there is nothing to ask, you see “Now save the copy”
   instead of this step.
5. **Copy.** Click “Save the Copy…”. You get one file, both repaired and made smaller. The app suggests the name “Book
   (fixed).xlsx”, the same in the Russian and the English interface. The result begins with “Causes fixed: …”; below it
   you see what was checked and what was changed.

**Until you click “Save the Copy…”, there is no copy.** The app keeps the fixes in a temporary file. If you close the
window, quit the app or open another workbook in this window, it asks, for example: “The repaired copy is not saved.
Close?” “Save…” opens the panel where you choose a place for the copy; once the copy is written, the window closes or
the other workbook opens. If you were quitting the app, it stays open: save the copy and quit again. “Go Back to the
Workbook” leaves everything as it is. “Close without Saving” removes the fixes, and later you will have to repair the
workbook again. If the copy cannot be saved right now, the question has no “Save…” button. Either way the original file
stays as it was. “Cancel” during the repair stops it, and your ticks stay.

### What the app repairs

The table lists the names of the checkboxes. On the screen you see only those that your workbook needs.

| Checkbox | What changes | What to check in the copy |
| --- | --- | --- |
| “Fix errors in how the file was written” | Data, formulas and the look of the sheets stay the same | Nothing. Without this Excel may not open the copy |
| “Fix places where something is already gone” | Places that point to drawings, colors, texts or sheets that are not in the file. The app cannot bring back what is gone | What is missing on the sheets. If you have an earlier copy with everything in place, better use that one |
| “Fix an extra quote in a number format” | Only the format is corrected, the numbers stay the same | How these numbers look |
| “Put a lost sheet back in place” | A sheet that is in the file, but that the workbook does not refer to, appears again | What is on this sheet. If you do not need it, you can delete it there |
| “Fix drop-down lists” | The lists hold the same values. The function `INDIRECT` takes the place of a direct reference to a table: Excel does not follow the name inside it | Open one of the lists: is everything there? If you rename the table later, you will have to correct the lists by hand |
| “Cut headers and footers to 255 characters” | The end of the text will not be printed | How the headers and footers look before printing |
| “Replace a wrong font name” | The text may become a little wider or narrower | Whether the text fits in the cells and on the printed pages |
| “Calculate again the cells that hold something other than a number” | Excel calculates the whole workbook when it opens: today’s date and random numbers will be updated | Whether the totals are right |
| “Replace a wrong font size” | The main font size of the workbook is used | Whether the size suits you. You can change it there |
| “Write the error #NUM! in place of values that are not numbers” | Formulas that use these cells will show an error too | The cells with `#NUM!`. If you know the right numbers, enter them there |
| “Use the standard colors and fonts” | Some cells may look different: the workbook’s own set is no longer in the file | The colors and fonts on the sheets. An earlier copy of the workbook may still have them |
| “Shorten sheet names to 31 characters” | You can enter a name of your own. The app corrects the references to the sheet inside the workbook, but not in macros, queries and formulas that build the name from text | Other workbooks that take data from this sheet: you will have to correct the name there by hand |
| “Give the names to each sheet separately” | On each sheet a name points to that sheet’s own cells | Whether the results of the formulas with these names are right |
| “Shorten text that is too long for a cell” | The cell keeps the start, 32,767 characters. The full text stays in the original workbook | Whether you need the end of the text there |
| “Replace the rounding function” | A similar function that Excel understands is used; the result may change | Whether the numbers are right. If the number and the rounding step have different signs, the result may change |
| “Keep the numbers instead of formulas with a wrong address” | The cell keeps its last value, but it will not be calculated again | Whether the numbers are right. If you know the address, enter the formula there again |
| “Fill in empty table headings” | The headings get the names of the table columns | Whether the headings suit you. You can correct them there |
| “Replace the text in table headings” | The name of the table column replaces the text in the cell | Whether the headings suit you. You can correct them there |
| “Use the ordinary font where none is described” | Some cells may look different | How the text looks. You can choose the font again there |

In a signed workbook one more required line comes first: the signature of the copy will no longer be valid, see
[Signed workbooks](#signed-workbooks).

### What the app only names

If even one cause cannot be fixed, there is no repair: Excel might not open such a copy either. The screen is called “We
cannot repair this workbook” and shows where the cause is and [what you can try](#what-you-can-try-yourself). This
happens if:

- cells use formatting that is not in the file;
- the file still has a list of formulas that are no longer on the sheets;
- the name of a table looks like a cell address, T1 for example;
- one formula is written for many cells at once and names a sheet;
- a formula lacks a value that it needs, for example ROUND(A1) instead of ROUND(A1,0);
- a formula holds an address that makes no sense, and there is no last value to keep;
- a sheet name is longer than 31 characters, and not every reference to it can be corrected;
- two sheets have the same name;
- the workbook has a Google formula that nothing can replace, see
  [If the workbook cannot be adapted](#if-the-workbook-cannot-be-adapted);
- a part of the file cannot be read;
- there is more than one way to correct it, and the app does not know the right one;
- more than 500,000 places need a fix.

### What you can try yourself

On the same screen, below the causes, there is the heading “What you can try” with steps to take in order:

1. Try opening the workbook in Excel. If Excel offers to repair it, agree and save the workbook under a new name.
2. If that does not work, open it in another program: Google Sheets, Numbers or LibreOffice. Google Sheets will receive
   your workbook for this: if it holds anything you may not share, take a program on your own Mac.
3. Correct there the places that SheetSlim named, and save the workbook as .xlsx.
4. Open the saved file here again.

What SheetSlim will then fix itself is written below: “After that we will fix the rest: …”. It does not know whether
another program will open the workbook: that depends on the file. If it is about a Google formula, the steps are
different: correct it in the Google spreadsheet, download the spreadsheet again and open it here. If there are more than
500,000 places, there are no steps.

### What the app does not promise

- **That Excel will open the copy.** The app does not open the copy in Excel. It checks something else: the copy has no
  cause left that the app knows of, and apart from the fixes the values, formulas and look of the sheets are as in the
  original workbook. If this is not so, the copy is not saved. But Excel has more reasons to refuse a file than the app
  knows.
- **That what is gone will come back.** Drawings, texts and colors that are not in the file cannot be taken from anywhere.
- **That a fix will guess what you meant.** Look at the places from the list of changes in the copy.

If the copy does not open, there is a cause that the app does not know of. Let Excel repair the copy and compare the
result with the original workbook.

### The list of changes

It is the same for a repair and an adaptation. After saving, “What was changed” lists every fix: “Place”, “Before”,
“Now”, “What is lost”. Until the copy is saved the third column is called “Will be”. The button “Save the Whole List…”
writes it to a CSV file. If the list is long or holds the shortened text of a cell, you can save it before the repair
too. You do not have to: the copy does not depend on the list.

**The file will hold sheet names, formulas and texts from the workbook**, including the full text of the long cells. Look
through it before you send it.

### If the repair did not work

The original file is intact, there is no copy, and your ticks are still there. The screen gives the reason:

- **After the repair one more cause was found**, or the corrected workbook could not be checked to the end. The app does not
  save such a copy.
- **Something that is not on the list would have changed.** This is a bug in SheetSlim, not in your workbook: [tell
  us](https://github.com/qhv7jb7n7v-design/sheetslim/issues), but do not attach the workbook or the list of changes.
- **There is not enough disk space.** The screen says how much is needed and how much is free.

## Styles

A workbook may collect thousands of cell styles that nothing uses: they come with sheets copied from other files. They do
not change how cells look, but they clutter the “Cell Styles” gallery, and the more there are, the longer Excel takes to
save the workbook. The file gets only a little smaller after the cleaning.

There are two operations: [removal of unused cell styles](#removal-of-unused-cell-styles) and
[merging of identical ones](#merging-of-identical-cell-styles). The other parts of the style table (fonts, fills, formats of
rules and tables) are only counted and shown.

## A workbook from Google Sheets

Google Sheets can save an Excel workbook, but it writes some formulas in another way than Excel reads them. Because of
this Excel may not open the workbook, or its cells may show `#NAME?` or a number that is no longer updated. The app
can adapt the workbook: write a copy where such formulas are changed. The original file is not changed.

### How to adapt

1. **Workbook.** In Google Sheets choose “File → Download → Microsoft Excel (.xlsx)” and open the file in SheetSlim. It is
   better to take the file straight from Google: if it was already saved in Excel, the app can change only frozen
   formulas.
2. **The start.** Click “Adapt for Excel”. The button is on the screen “Excel may not open this workbook” or on the
   “Findings” step, and in the advanced view in “Problems”. If there is no button, there is nothing to
   change, or the app cannot do it.
3. **Changes.** Under the heading “What we will change” there are checkboxes, one for each kind of change. “Show the
   changes” opens a list: the place, what is there and what will be. If one line of the list is about many cells, both
   numbers are shown: how many cells and how many lines. The text under a checkbox says what to check in the copy.
   Nothing is ticked in advance. Tick every line and click “Adapt for Excel”: you cannot make only some of the changes.
4. **Permissions.** The workbook can be made smaller at once, as in the [simple view](#simple-view). You do not have
   to tick anything.
5. **Copy.** Click “Save the Copy…”. The app suggests the name itself: “Book (fixed).xlsx”. If you close the workbook
   earlier, the app [asks about the unsaved copy](#how-to-repair).

If Excel can open the workbook as it is, you do not have to adapt it. “Back” returns to making it smaller; in the advanced
view, “Go Back to the Workbook without the Changes” does.

### What the app changes

On the screen you see only the checkboxes that your workbook needs.

| Checkbox | What changes | What to check in the copy |
| --- | --- | --- |
| “Write cells the way Excel reads them” | The values and the meaning of the formulas stay the same. `MINIFS`, `IFS` and `LAMBDA` belong here, for example | Nothing: only the way they are written changes |
| “Make formulas work again, though the answers may differ from Google” | Formulas such as `SORT` and `UNIQUE` calculate again. Each place says how the answer may differ | Whether these cells match the Google spreadsheet |
| “Replace formulas with similar Excel formulas” | Descending sorts, ranges in `{…}` and some other formulas are written in another way | Whether these cells match the Google spreadsheet |
| “Keep the last values instead of formulas” | The numbers and texts are the same but will not follow the data | Whether the values are right. The formulas themselves stay only in the original workbook |
| “Bring back errors that became plain text” | A text such as `#N/A` becomes a real error, and sums with it show an error too | The sums that take these cells |

How the answer may differ:

- Excel may take “Anna” and “anna” for one and the same;
- texts and blank cells may be sorted in another order;
- blank cells may become zeros;
- a decimal number inside a text may look different: 25,5 instead of 25.5;
- if a formula fills several cells, the result stays in them and does not grow with the data.

Older versions of Excel lack some of the new functions and show `#NAME?`. Open the copy in Excel 2024 or Microsoft 365.

### What a frozen formula is

Not every Google formula has a counterpart in Excel. Google then puts a ready answer into the file, as it was on the
day of the export. This happens with `QUERY`, `IMPORTRANGE`, `GOOGLEFINANCE`. The cell looks as usual, but its value
no longer changes, even when the data do. In the copy only the value stays in place of such a formula, and the earlier
formula is in the list of changes.

If you need fresh data, update the spreadsheet in Google, download it again and adapt it once more. If a macro, a name or
another formula may look at a frozen formula, the app leaves it alone.

### What to look at yourself

The app does not change these places, it lists them under “Have a look yourself”. They do not keep the workbook from
opening:

- **`TEXT` with codes for dates and numbers.** A Russian Excel may show `yyyy` instead of 2026. If the workbook will be
  opened there, use Russian codes, for example `"ДД.ММ.ГГГГ"` and `"0,00"`.
- **Functions that Excel does not have,** such as `ISEMAIL`. There will be `#NAME?`. Use another formula or keep the value
  instead of it in the Google spreadsheet.
- **Functions that may work differently in Excel,** such as `REGEXEXTRACT`. Enter the formula in Excel again and
  compare the answer.
- **Pictures from a link** (`IMAGE`). Insert them in Excel again.
- **Formulas outside the cells:** in conditional formatting, data validation, names.

### What an adaptation does not promise

- **That the answers will match Google.** The app does not calculate the results of formulas or compare them with Google.
  Compare the places from the list with the spreadsheet yourself.
- **That Excel will open the copy.** The app checks that the copy has no cause that it knows of, and that apart from the
  changes everything is as in the original workbook. It does not open the copy in Excel.

### If the workbook cannot be adapted

The screen “We cannot adapt this workbook” appears if there is nothing to put in place of even one formula because of
which Excel may not open the workbook:

- the cell holds no answer, or it shows an error;
- the formula is not in a cell but in conditional formatting, data validation or a name;
- a sheet could not be read to the end;
- more than 500,000 places need a change.

Correct this in the Google spreadsheet, download it again and open it here. The app does not adapt files in the strict
Open XML format (Strict), .xlsb workbooks and .xlam add-ins: download the spreadsheet from Google as an ordinary
.xlsx.

### If the workbook is broken as well

When a workbook has both Google formulas and other causes for Excel not to open it, the app offers a
[repair](#repairing-a-workbook) first. One list holds both the broken places and those Google formulas because of
which the workbook may not open. Every line has to be ticked, and there is one copy.

The other Google formulas stay as they were, and the app says so below the list. To change them too, open the finished
copy here and click “Adapt for Excel”. The command `xlopt adapt` does everything at once.

## Comparing two versions

If two people edited a workbook, or some time has passed, the app shows how the new version differs from the old one. It
only reads both versions.

### How to compare

1. Choose “File → Compare Workbooks…” (⇧⌘D), or “Compare Two Versions of a Workbook…” on the first screen.
2. Give the old version, “Before”, and the new one, “After”. You can drop both workbooks at once. If the order is wrong,
   press “Swap”.
3. Press “Compare”. The changes are shown sheet by sheet; you can search them and filter them by kind.

First come the sheets where cells, formatting, rows or columns changed, in the order of the workbook. After them come
the others: new, removed and renamed ones and those where Excel only recalculated formulas. The changes of the whole
workbook, such as names, are at the end.

An inserted row or column does not make every cell below it or to its right changed: the app first finds which rows and
columns correspond. If the table has a column whose values do not repeat, for example an item code, choose it in “Match
the rows by a column…”: this is more exact. If three or more neighboring cells of one column or row have the same
edit, the list has one line for them: for example, “A2:A3799”. The counts still include every cell. Cells that nobody
edited and Excel only recalculated are shown apart.

Values, formulas, rows, columns, sheets, notes, merged cells and defined names are compared. Of charts, images, macros and
links the app only says that they changed. Cell formatting is compared if you tick “Compare the formatting too”. What
is not compared is written on the screen and in the report.

### A workbook with marks

“Save a Workbook with Marks…” writes a copy of the new version. Its data, formulas and cell formats stay the same, and
this is added:

- **The sheet “Changes”** comes first. It lists everything that changed. Removed rows, columns and sheets are only there.
- **Color.** Changed, added and moved cells are highlighted by conditional formatting.
- **Notes.** They say what was there and what is there now. If three or more neighboring cells of one column or row have
  the same edit, there is one note, at the first of them, and it names all these cells. An added row or column has it at
  its first filled cell. If a cell already has a note of yours, it stays and no second one is added. When there are very
  many changes, not all of them get notes: the app says how many have none. What was removed cannot have a note: the new
  version does not have those cells.

If a text or a formula is longer than 200 characters, the list, the report and the notes show its beginning and the
place of the first difference, with an ellipsis for what is left out.

If you do not need a workbook with marks, “Save a Report…” writes the same list to a PDF. A very long list does not go
into it whole, just like [the analysis report](#analyzing-a-workbook). The command `xlopt compare` with `--report`
writes all of it.

### How to remove the marks

Do this in the workbook with marks, not in your own, and repeat it on each sheet that has them:

- **Color:** Home → Conditional Formatting → Clear Rules → Clear Rules from Entire Sheet. Your own rules on the sheet go too.
  To keep them, choose Manage Rules there and delete only the rules with the formula `=TRUE`.
- **Notes:** select the whole sheet, then Review → Delete. Your own notes on the sheet go too.
- **The sheet “Changes”** is deleted like any other sheet.

The simplest way is to take the new version: it has no marks.

### What cannot be compared

`.xlsb` and `.xls` workbooks, workbooks with a password, add-ins and damaged files. The screen says what to do with them.
Workbooks that are too large, with more than 6 million filled cells, are not compared either.

## Optimization in the advanced view

1. Click “Optimize the Workbook…” on the “Overview” (or press ⇧⌘O). Low-risk operations are already selected.
   Medium-risk ones are not, and their cards are marked “needs confirmation”.
2. Select the operations you need. “Total of the selection” shows how large the file will be.
3. Click “Save an optimized copy…” (⌘S). If medium-risk operations are selected or the workbook is signed, the app asks
   you to confirm each consequence separately.
4. Choose a place. The app suggests the name “Book (optimized).xlsx”.
5. Open the copy in Excel and look at the main sheets. Only then decide what to do with the original.

After saving, the result screen says what was checked and shows the size before and after. Enter opens the copy in Excel
if it is on this Mac. “Change the Selection” leads back to the operations.

The savings of single operations cannot simply be added up: a part of them is shared. Trust “Total of the selection”.
While it is marked “approximately”, it is an estimate and may be too high; “exact” means that the size of the copy has
been calculated. The other sums are under “How it is counted”.

To save the optimization report, use the result screen (“Save report…”) or “File → Export Report → Optimization Report”.

## Confirmations

Medium-risk operations are marked “needs confirmation” and are not selected beforehand. They do not change the look of
the sheets or the values, but they may get in the way of later work. In the advanced view, before saving the app shows the
window “Confirm before saving”, where you tick each consequence separately. The [simple view](#simple-view) has
checkboxes on the “Permissions” step instead of the window. In `xlopt` you write a name after `--confirm` instead.

| In the window | When it is asked | What you risk | Name for `--confirm` |
| --- | --- | --- | --- |
| Digital signature | the workbook is signed, with any operation | the signature of the copy becomes invalid | `signedPackage` |
| Iterative calculation | the service records of the calculation order are removed, and iterative calculation is on or could not be determined | the result may change after a recalculation | `iterativeCalculation` |
| Printer settings | printer settings are removed | the tray, two-sided printing and other driver settings are reset | `printerSettingsReset` |
| Used range | empty cells or formats are removed in a workbook with macros | a macro may go through fewer rows | `usedRangeChange` |
| Format for future input | formats of rows and columns past the data are removed | the format has to be set again, and 00123 entered later may turn into 123 | `futureInputFormat` |
| Sheets without data | sheets without data are cleaned | blank forms lose the formats set in advance | `blankSheetFormats` |
| Conditional formatting rules | identical rules are merged | editing a merged rule changes its whole range | `conditionalFormatMerge` |
| Remove unused names | names are removed | other workbooks, documents and queries that need them will show an error | `definedNameRemoval` |
| Remove ordinary and hidden names | the group “Ordinary” or “Hidden” is ticked | names for navigation and settings of add-ins are lost | `plainNameRemoval` |
| Remove unused external links | external links are removed | the values that the workbook remembered from the links are lost | `externalLinkRemoval` |
| Macros and style names | styles are removed or merged in a workbook with macros | a macro that refers to a style by name will stop with an error | `macrosMayUseStyleNames` |
| Merging styles | identical styles are merged | editing a merged style changes all its cells | `namedStyleMerge` |

If one of the consequences does not suit you, click “Do not do this” under it in this window of the advanced view: the
operations that need that confirmation are deselected. There is no such button for the signature.

The original file does not change: if a consequence shows up, go back to it.

## Operations

The sections are called as the operations are called in reports. The name on the card in the app is shorter; it is
given at the start of the section.

### Recompression of parts

Card: “Pack the file more tightly”.
`PKG-001`, low risk. The same data is compressed more tightly, the content of the parts does not change.

**When not to select it:** we know of no such case.

### Removal of the service records of the calculation order (calcChain)

Card: “Remove the service records of the calculation order”. `PKG-003`, low risk. Removes the list of the order in which
Excel calculated the formulas. Excel builds it again when it recalculates. Formulas and values stay.

**When not to select it:** iterative calculation is on in the workbook and the result depends on the order of
recalculation. If such calculation is on, or this could not be determined, the risk is medium and the confirmation
`iterativeCalculation` is needed.

### Removal of the thumbnail

Card: “Remove the file preview image”.
`META-001.thumbnail`, low risk. Removes the preview image stored in the file.

**When not to select it:** the preview of the workbook in Finder matters to you. We have not checked how exactly Finder
shows a workbook without a thumbnail.

### Removal of printer settings

Card: “Reset printer settings”.
`META-001.printerSettings`, medium risk, confirmation `printerSettingsReset`. Removes printer driver settings, for
example the tray and two-sided printing. Paper size, orientation, scale and margins stay.

**When not to select it:** the workbook is printed with special printer settings. If you do select it, check printing on
the copy.

### Removal of empty cells past the data

Card: “Remove empty cells past the data”.
`RANGE-001`, low risk; medium in workbooks with macros. Removes empty cells below and to the right of the data that have
a format but show nothing on the sheet. They usually appear when a format was dragged over thousands of spare rows.
Cells with fills, borders, protection and visible alignment stay, and so do those that the height of a row depends on.
In workbooks with macros the confirmation `usedRangeChange` is needed.

**What you risk:** data entered there later may get the default format. You will have to set the format again, and 00123
may turn into 123.

**When not to select it:** data will still be entered into the prepared rows.

### Cleaning of sheets without data

Card: “Clean sheets without data”.
`RANGE-001.noData`, medium risk, confirmation `blankSheetFormats`. Does the same on sheets that have neither values nor
formulas. By default such sheets are not changed. In workbooks with macros the confirmation `usedRangeChange` is needed
as well.

**When not to select it:** the workbook has blank forms or templates, see
[Blank forms and templates](#blank-forms-and-templates).

### Removal of formats of rows and columns past the data

Card: “Remove the format of empty rows and columns past the data”.
`RANGE-002`, medium risk, confirmation `futureInputFormat`. Removes the format set for whole empty rows below the data;
for empty columns, only if the row heights do not depend on it. Column widths, row heights, fills and borders stay. The
format of a column that holds data does not change. In workbooks with macros the confirmation `usedRangeChange` is
needed as well. The operation tidies up and rarely saves space; the file may even grow a little.

**When not to select it:** columns have a format set in advance for future data, for example date or text.

### Merging of identical conditional formatting rules

Card: “Merge identical conditional formatting rules”.
`RANGE-003`, medium risk, confirmation `conditionalFormatMerge`. Identical rules, multiplied by copying rows, become one
rule with a common range. The file may not get smaller.

**When not to select it:** you are going to change identical rules in different places separately.

### Removal of unused defined names

Card: “Unused defined names”.
`NAME-001`, medium risk, confirmation `definedNameRemoval`. Removes names that nothing in the workbook itself uses. They
are in four groups, and the checkbox is on a group:

| Group | What it is | Ticked at first |
| --- | --- | --- |
| Broken | the name refers to something deleted, its formula has `#REF!` | yes |
| Point to other workbooks | the name refers to another file | yes |
| Ordinary | the other visible names | no |
| Hidden | names hidden from the Name Manager | no |

Ordinary and hidden names also need the confirmation `plainNameRemoval`. The card itself is not selected until you turn
it on. “Show the list…” opens the names: the name, the sheet, the group and what it refers to. The list holds everything
that can be removed, unticked groups included, and can be saved to a file. Link addresses and URLs in it are replaced by
hashes, but other text of a name, such as a server name or an e-mail address, stays readable: check the list before you
send it.

**What you risk:** references to these names from other workbooks, Word documents, queries and macros outside cannot be
checked. They will show an error. A name that a macro composes from pieces is not found. If formulas compose names from
pieces (INDIRECT, EVALUATE), only broken names are offered for removal. An address in HYPERLINK composed from pieces is
not recognized either: the name it leads to may be removed.

**When not to select:** the names were made for navigation, for another workbook or for an add-in.

### Removal of unused external links

Card: “Remove unused external links”.
`LINK-001`, medium risk, confirmation `externalLinkRemoval`. An external link is a reference to another workbook.
Removes the links that nothing refers to, with the values that the workbook remembered from them.

A link that only an unused name holds goes together with that name. While the name is not selected, the card says how
many links can be removed together with the names. The figure on the card is what the links add to the saving of the
selected names.

**When not to select:** you need the values remembered from the link and the other workbook itself is gone.

### Removal of unused cell styles

Card: “Remove unused cell styles”.
`STYLE-003`, low risk; medium in workbooks with macros, confirmation `macrosMayUseStyleNames`. Removes custom cell
styles that no cell uses and no table or PivotTable refers to by name. Built-in styles of Excel are not removed. A style
whose name stands in the text of a macro stays; if the macros could not be read, the program says so. Cells look the
same.

**What you risk:** a style name that a macro composes from pieces or takes from a cell is not seen, and such a macro will
stop with an error. Other workbooks and add-ins that take a style of this workbook by name cannot be checked.

**When not to select it:** the styles were prepared to be applied later.

### Merging of identical cell styles

Card: “Merge identical cell styles”.
`STYLE-002`, medium risk, confirmation `namedStyleMerge`, in workbooks with macros `macrosMayUseStyleNames` as well.
Cell styles that look the same become one. The built-in style stays. Cells look the same, but some of them will have
another style name.

**What you risk:** editing a merged style changes all its cells at once. Add-ins and macros that look a style up by name may
not find it or may get another answer. After a merge into the Normal style, Ctrl+End may stop earlier.

**When not to select it:** styles that look alike differ in meaning and you are going to change them separately. The operation
is not offered if the workbook has a `GET.CELL` or `EVALUATE` formula of Excel 4 macros. In workbooks with macros it is
enough that these words with a bracket stand in the text of a cell: a macro may run that too.

## Special cases

### Blank forms and templates

To the app, an empty form is a sheet that has no data, only formats. By default the app leaves it alone. If you select
“Cleaning of sheets without data”, the formats set in advance in the empty cells of the form are lost: you will have to
set them again, and 00123 may turn into 123. The visible formatting stays, so you will notice the loss only when you
enter data.

A form with headings or labels is already a sheet with data. Its empty cells below and to the right of the labels are
removed by `RANGE-001`, which is selected by default. **If such a form is still to be filled in, deselect that operation.**

### Workbooks with macros

Macros are copied unchanged. But a macro may look for the last row through `UsedRange` or `SpecialCells(xlLastCell)`, and
after the cleaning the used range may get smaller. That is why removing empty cells and formats in such workbooks needs
the confirmation `usedRangeChange`. After the optimization, run the main macros on the copy and compare the result.

If a macro refers to conditional formatting rules by number, check it after merging rules as well.

Names and external links are searched for in the text of the macros too. A name that a macro composes from pieces is not
found, and the same goes for a style name. If the text of the macros cannot be read, the only names removed are the
broken ones and those that point to other workbooks.

In the simple view the “Findings” step says: “The macros stay as they are. We do not run them.” Everything that needs
your consent only because of macros is gathered in one question, “Clean sheets and styles”. The other questions stay
separate, with a sentence added:

- resetting the format of empty rows and columns: “A macro that looks for the last row, or reads the format of empty
  cells, may work differently”;
- unused names: “A macro that puts such a name together from pieces may stop working”, and if links are removed too, “A
  macro that uses these links may stop working”;
- merging rules: “A macro that refers to rules by number may work differently”.

If the macros could not be read, the questions about names and about cleaning sheets and styles say so: it is not known
whether the macros need what the app will remove.

After saving, the app reminds you to run the main macros on the copy and compare the results.

### Conditional formatting

- Rules are merged if they have the same condition and format and the result in a cell does not depend on the range the
  rule applies to.
- Identical rules may stay if another rule acts between them on the same cells.
- Of the rules for duplicate and unique values, top and bottom, above and below average, only exact copies on the same
  range are removed.
- Color scales, data bars and icon sets do not change.
- Rules of PivotTables, rules with random numbers and rules whose formula could not be read are not merged.
- If the rules of a sheet are too complex to compare, they stay as they are on that sheet.

After the merge, editing a merged rule changes its whole range at once.

### Signed workbooks

A digital signature is valid only for an unchanged file. In any optimized copy it becomes invalid, so the app asks for the
confirmation `signedPackage`. The signature of the original file is not affected. If you need a signature, sign the copy
again.

In the simple view a signed workbook always has the “Permissions” step, and its first line is a required checkbox, “Save
the copy without a valid signature”. If there is nothing else to ask, the step is called “We need your consent”. Without
the tick the copy is not saved: the button “Save the Copy…” shows the hint “Tick the first line”.

### When Excel may not open the workbook

Instead of “Findings” the step “Repair” opens, with the heading “Excel may not open this workbook”. The workbook has to be
repaired first and can be made smaller then: both go into one copy. How this works is described in
[Repairing a workbook](#repairing-a-workbook), and what the warning itself means in
[“The workbook may not open in Excel”](#the-workbook-may-not-open-in-excel).

If the “Findings” step says “The cause is in the original workbook, and the copy will behave the same” instead, no
repair is offered for this workbook.

If it is all about Google formulas, the button is “Adapt for Excel” instead of “Repair the Workbook”, see
[A workbook from Google Sheets](#a-workbook-from-google-sheets).

### When the workbook cannot be optimized

Instead of the sizes, the “Findings” step shows “This workbook cannot be optimized”, the reason, what to do and the
button “Another workbook”. This happens with the old .xls format, a workbook with a password, a damaged file, a file
written with errors, a file whose extension does not match the content, an add-in, a file that is not an Excel workbook,
or a file that this version cannot read. The same goes for a workbook in which the name of a sheet file inside it has a
space: Excel does not open it (this is not about the name of the sheet). In most cases it helps to open the file in
Excel, save it again and open the new file here. For a workbook with a password, remove the password first. An add-in
can only be inspected in the advanced view.

### When the workbook is already compact

The screen says “This workbook is already compact”, and below: “Nothing unneeded was found. There is no reason to save a
copy.” This is not an error: the app has nothing to remove in this workbook, or removing it would not make the file
smaller. No copy is created, and “Another workbook” starts again.

The app says the same if the copy would be only slightly smaller: by less than 10 KB and less than 1%. Then, or if there
is still something to remove in the advanced view, the second line is different: “It can hardly be made any smaller. There
is no reason to save a copy.” You can still save a copy in the advanced view.

If there is a noticeable gain left in the advanced view, the screen has another title, “The program can hardly make this
workbook smaller by itself”, and says below how much more can be removed there.

### When the plan could not be made

The “Findings” step shows “We could not make an optimization plan” and the reason. There is an “Another workbook”
button.

### When everything is turned off in the advanced view

If you turned off every action in the advanced view and there is nothing to tick in the simple view, the main button
does not work, and the line under it says: “Everything that can be removed is turned off in the advanced view. Tick at
least one action there.”

## Checking the copy, and refusals

The copy is first written to a temporary file and appears in the chosen folder only after the check:

- **File check:** the copy can be read, untouched parts match the original ones, the relationships between parts are
  intact, the original file has not changed.
- **Comparison of sheets:** if an operation changed cells, rows, columns or rules, the values, formulas and visible
  formatting are compared with the original ones. After names, links and styles are removed, the app checks that nothing
  refers to what is gone and that the cells look the same.

The check does not replace opening the copy in Excel: the app does not see how Excel itself will show the workbook. That
is why before a release we open copies of test and public workbooks in Excel. The copies made by version 1.0 were
checked in the Russian Excel for Mac, and none was damaged; version 1.1 wrote exactly the same copies of all the check
workbooks that 1.0 copied too. In the Russian Excel for Windows (16.0.14334, one computer) the copies of version 0.5
were checked: none was damaged either, but one difference was found: in a test workbook whose sheet has a row height of
its own, 17 rows without data became 1.1 points taller. Version 1.0 fixes this, but versions 1.0 and 1.1 have not been
checked in Excel for Windows yet. Not checked: the English Excel, printing and macros on Windows, and the app with
VoiceOver.

### When the check refuses the copy in the simple view

The screen “The copy is not saved” says what happened; the original file is intact.

- **The copy would differ from the original workbook.** The app does not save such a copy. When it can, the screen names
  the likely cause, one action.
- **“The copy came out with an error, so we did not save it.”** This is a bug in SheetSlim, not in your workbook.
  “Details” says which report you can attach if you write to us about the error: it holds the names of the file, sheets
  and tables and other names from the workbook, so look through it before you send it.

The button “Save Without It…” removes the named action and opens the window where you choose the place again. If the
action cannot be identified, several actions are named, the copy came out with an error or the refusal happens again,
the button is “Save Without Cleaning…”, and the screen says: “You can save a copy without cleaning: the file will only
be compressed.” “Back” returns to the step you saved from. If that copy is not saved after all (you close the window
where you choose the place, or cancel the writing), your earlier ticks come back.

### Why the copy was not saved

Whatever the refusal, the original file stays as it was. The app gives the reason on the screen and the technical side
in “Details”.

| What you see | What it means and what to do |
| --- | --- |
| “The result check failed” or “Copy not saved: the check found a difference” | There is no copy, and the original file is intact. Most likely this is an error in the app. Click “Change the Selection”, deselect the operations that change sheets, and [tell us](https://github.com/qhv7jb7n7v-design/sheetslim/issues) |
| “The copy cannot be saved” | The file is damaged or built in an unusual way and cannot be changed safely. The reason is in “Details” and on the “Overview”. Try to open the workbook in Excel, save it again and open the new file here |
| “The original file has changed” | It was saved after the analysis. Open it again |
| “It cannot be saved here” | You chose the original file itself, or the extension is not the same as its extension. Choose another name or place |
| “The copy could not be written” | There is too little space, a disk error, or this disk does not allow a safe write. Free some space or choose a folder on this Mac |
| “A part of the workbook cannot be read” | Most likely the file is damaged. Open it in Excel, save a copy and try with that copy |
| “Internal error” | This is an error in the app. Open the workbook again; if that does not help, deselect some of the operations and [tell us](https://github.com/qhv7jb7n7v-design/sheetslim/issues) |
| The button “Save an optimized copy…” is not available | No operation is selected, the selected ones do not make the file smaller, or the original file is still being checked. The reason is under the button |
| “There is nothing to optimize here” | The selected operations do not make the file smaller. No copy is created |

## What saved reports contain

Look a report through before you send it: the names of files and sheets may themselves tell too much. A PDF
holds the same as the Markdown.

| File | What it contains | What it does not |
| --- | --- | --- |
| Analysis report | the file name and the SHA-256; the names of sheets, tables and PivotTables, VBA code names; up to 200 unused names; up to five style names; the addresses of cells with problems (up to five in a line), the names of errors and functions | the path of the file; cell values; the text of formulas; the addresses of external links and images, which are replaced by hashes |
| Optimization report | the SHA-256; the sizes; what was done and what was not; the names of sheets | the file name and path; cell values; the removed names themselves, only their number |
| List of names and links (“Save the list…”, `--removed-list`) | the names, their sheets and what they contain; link addresses and URLs are replaced by hashes | cell values. But what a name contains stays readable: it may be a number, a text, a server name or an e-mail address |
| List of changes after a [repair](#repairing-a-workbook) or an [adaptation](#a-workbook-from-google-sheets) (“Save the Whole List…”) | the names of sheets and tables, addresses, formulas and texts before and after the fix, the full text of shortened cells | what was not changed |
| Comparison report (of the app and of `xlopt compare`), the sheet “Changes” and the notes in the copy with marks | the names of both files and of the sheets, addresses, defined names; values, formulas and texts of changed cells, the content of added and removed rows, labels of rows and columns | what did not change, except those labels |
| `xlopt validate` report | the names of both files, the names of the sheets that differ, the removed names | cell values |

The SHA-256 is a fingerprint of the file. The workbook cannot be restored from it, but it can show that two people have
the same file.

## The panel in Excel

The SheetSlim panel opens inside Excel, on Mac and on Windows. It checks the open workbook and removes from it what you
ticked.

**The panel changes the open workbook, and you save it.** This is how it differs from the app: the app leaves the original
file alone and writes a copy. Only the app can make a file smaller, repair a workbook or adapt one from Google Sheets.

The panel is not part of the app. How to install it is described
[below](#how-to-install-update-and-remove-the-panel).

### How to check and clean up a workbook

1. **Open the panel.** On the Home tab click “SheetSlim (dev)”, then “Check the Workbook”. The mark (dev) means that
   the panel was installed by hand. Changes you have not saved yet are
   checked too. With a large workbook this can take tens of seconds; “Cancel” stops the check.
2. **Health.** The panel shows what can be cleaned up here, what only you can correct and what the app does. Click a line
   to learn more. “Show in Workbook” takes you to the cell. If there is nothing to clean up, there are no further steps.
3. **What to clean up.** Tick what you agree with. Nothing is ticked in advance. The tick is your consent: there is no
   second question. Then click “Clean Up”, or “Next” if the step with the copy comes first.
4. **The copy.** If the workbook may have unsaved changes, the panel first offers “Save a Copy…”. When the copy is
   there, click “Yes, Clean Up”. You can also choose “Clean Up Without a Copy”.
5. **The clean-up.** Do not close the panel or edit the workbook. “Stop” works until the removal of styles begins.
6. **Result.** How many there were and how many are left, the comparison, and how to undo. Look at the main sheets and save
   the workbook.

### What can be removed

| What | When to leave it off |
| --- | --- |
| Broken names and names that point to other workbooks. A name is a label for cells, such as “Total_2019”. A broken one has lost its cells: they were deleted | If another workbook, a Word document or a query refers to them: it will show an error |
| Working names that the workbook does not use | If you use them yourself, or another workbook, a Word document or a query refers to them. Hidden names may hold the settings of add-ins |
| The format of empty rows below the data. Rows with a fill or borders stay | If you are going to add data below: its format will need setting again, and 00123 may turn into 123 |
| Cell styles that the workbook does not use. Cells will look the same, and Excel will save the workbook faster if there are many unneeded styles | If you are not ready to accept that they **cannot be brought back** |

Sometimes names mention each other and can be removed only if you tick both lines about names. The panel says so. It warns
about macros, Power Query queries and a signature above the checkboxes: read this before you tick.

### Save a copy, and mind the undo

Click “Save a Copy…”. On a Mac a save window opens. On Windows there may be none: the file goes straight to the Downloads
folder. The panel cannot see whether it was written, so check yourself.

| Where | What undo brings back |
| --- | --- |
| Excel for Mac (16.118 checked), styles **not** removed | ⌘Z brings back the names and the format of rows. Click the grid first. If not everything is back, press it again |
| Excel for Mac, styles removed | Nothing, not even your earlier changes |
| Excel 2021 for Windows | **Nothing of what the panel did.** Ctrl+Z may not undo your own earlier changes either, even if you only checked the workbook |

Other ways back:

- **Close the workbook without saving** and open the file from the disk. Everything you had not saved before the clean-up is
  lost. With AutoSave on, or when several people work in the workbook, this does not help: the changes are already in the
  file.
- **Open the copy.** While the result screen is open, you can save a copy from before the clean-up with “Save the Earlier
  Workbook…”.
- **Version history,** for workbooks in OneDrive and SharePoint. The whole workbook goes back, so changes others made after
  that version are lost too.

**If AutoSave is on or others are editing the workbook,** the changes go to the file and to other people at once. The panel
warns you but does not refuse. It is better to turn AutoSave off or to wait until nobody is working in the workbook.

### How the panel compares the workbook

The panel notes how the workbook was before the clean-up, and after it compares the values, the formulas and the look of the
sheets. It removes styles last, after the first comparison.

- **“We compared the values, the formulas and the look of the sheets: all as before.”** You can save. Excel may have
  recalculated formulas with the current date or random numbers; the panel says so.
- **“Something else has changed”.** Click the grid, undo the clean-up and click “Undone, Check”.
- **“Do not save this workbook”.** Close it without saving and open the file from the disk, or the copy.
- **“We could not compare”.** What was not needed is gone, but the panel could not compare the workbook. Look at the sheets
  yourself.

The comparison does not replace your own look: check the main sheets. If the workbook has macros, run the main ones and
compare the results.

### What the panel cannot do

- **It does not take workbooks over 60 MB on a Mac and over 25 MB on Windows.** What counts is the size at which Excel hands the workbook over, not the size of
  the file: our 20 MB workbook reached the panel as 24 MB. Open such a workbook in the SheetSlim app, which exists only for
  Mac.
- **It checks only .xlsx and .xlsm.**
- **It does not clean up a workbook with a protected structure,** it only shows what it found. On a protected sheet it leaves
  the rows and names alone. It does not take the protection off itself.
- **It does not clean up a workbook opened as read-only.** Save it under another name.
- **It does not break links to other workbooks.** If only the removed names used a link, Excel removes the link itself.
- **It does not clear empty cells to the right of the data or sheets without data.** The app does that.

### How to install, update and remove the panel

There is no ready-made installer yet. The panel opens from your own computer, so it takes commands in Terminal or
PowerShell, a certificate for 30 days and a window that stays open while you use the panel. All the steps are in the
[instructions](../../Addin/README.md#sheetslim-in-excel-installing-it-for-testing).

- **Install.** Prepare the folder of the panel, run its script, trust the certificate and restart Excel. On a Mac the button
  appears on the Home tab. On Windows, the first time open Insert → Add-ins, then the arrow next to My Add-ins, and choose
  “SheetSlim (dev)” under Developer Add-ins.
- **Update.** The panel does not update itself. Replace its folder with the new one and open the panel again.
- **Remove.** Run the installation script with `--remove` on a Mac or `-Remove` on Windows. Restart Excel and delete the
  folder of the panel. On a Mac also delete the `localhost` certificate from Keychain Access; on Windows the script does it.

If the computer forbids scripts, the certificate or add-ins, do not get around that: ask the administrator.

### Privacy

- The workbook stays on your computer: the panel checks it there and sends it nowhere.
- The internet is needed: to run an add-in, Excel loads a library from a Microsoft server. What other requests this library
  makes is up to Microsoft.
- When you save the workbook, Excel itself adds a mark of the SheetSlim panel to it. The mark holds none of your data. On our
  computers such a workbook opened without questions; what a person without the panel will see, we have not checked.

### Where we checked the panel

Only on our own test workbooks, up to 20 MB: in the Russian Excel for Mac 16.118 and the Russian Excel LTSC 2021 for
Windows. In an old Excel there may be no button, or the panel says that this version will not do.

Not checked: Microsoft 365 and Office 2024 for Windows, the English Excel, AutoSave and working together, workbooks with
macros, work without the internet, screen readers (VoiceOver and others).

### If something is wrong with the panel

**There is no SheetSlim button.** Quit Excel completely and open it again. Look in Home → Add-ins, and on Windows in Insert →
Add-ins, the arrow next to My Add-ins.

**The panel is empty or does not load.** Check that the window you started it from is open. If the panel stopped working
after a month, the certificate has expired: you need a new one, see the
[instructions](../../Addin/README.md#when-it-does-not-work).

**“The check could not be loaded”.** Check that there is internet and that the window you started the panel from is open.

**“Excel did not hand over the workbook”.** Finish typing in the cell, close any Excel dialogs and try again.

**Excel on Windows asks about saving although you changed nothing.** This can happen as soon as the panel is opened. If you
made no changes, you do not have to save.

## The xlopt command line

`xlopt` does the same as the app. The [README](../../README.md#the-xlopt-command-line) describes how to install it.

A report on a workbook:

```bash
xlopt analyze Book.xlsx --lang en
```

The plan and the exact size of the copy, nothing is written:

```bash
xlopt optimize Book.xlsx --dry-run --lang en
```

A copy with all low-risk operations:

```bash
xlopt optimize Book.xlsx --out Book.small.xlsx
```

Keep the empty cells past the data:

```bash
xlopt optimize Book.xlsx --out Book.small.xlsx --skip RANGE-001
```

Add medium-risk operations:

```bash
xlopt optimize Book.xlsx --out Book.small.xlsx --confirm futureInputFormat,conditionalFormatMerge
```

A workbook with macros:

```bash
xlopt optimize Book.xlsm --out Book.small.xlsm --confirm futureInputFormat,usedRangeChange
```

Remove unused names (broken ones and those that point to other workbooks) and external links, and write the list of what
was removed to a file:

```bash
xlopt optimize Book.xlsx --out Book.small.xlsx --confirm definedNameRemoval,externalLinkRemoval --removed-list removed.txt
```

Clean the sheets without data too, if none of them is a blank form:

```bash
xlopt optimize Book.xlsx --out Book.small.xlsx --confirm blankSheetFormats
```

`--skip RANGE-001` leaves out the cleaning of sheets without data too. `--out` must have the extension of the original file.

To repair a workbook that Excel may not open, first look at what would change:

```bash
xlopt repair Book.xlsx --lang en
```

Then accept the list and write the copy:

```bash
xlopt repair Book.xlsx --accept all --out "Book (fixed).xlsx" --list changes.csv
```

`all` leaves out the five kinds with which a part of the data or a formula is lost: `header`, `not-number`, `long-text`,
`rounding`, `address`. You have to name them yourself, for example `--accept all,long-text`; otherwise there is no copy (code
5), and the command says what is missing. Accept them only if the loss suits you: the earlier texts and formulas are written
in full by `--list`, while the screen shows only the length of a long text.

There is a copy only if everything is accepted; the first command names the kinds you need. The copy is made smaller at
once; with `--no-optimize` it is only repaired. `--sheet-name "old=new"` sets your own name for a sheet. The `--list`
file holds sheet names, formulas and texts of the workbook: look it through before you send it. More about the repair is
in [Repairing a workbook](#repairing-a-workbook).

To prepare a workbook downloaded from Google Sheets for Excel, first look at what would change:

```bash
xlopt adapt Book.xlsx --lang en
```

Then accept the list and write the copy:

```bash
xlopt adapt Book.xlsx --accept all,formula-to-value --out "Book (fixed).xlsx" --list changes.csv
```

`all` leaves out the three kinds that lose a formula or an earlier value: `formula-rewritten`, `formula-to-value`,
`error-value`. Name those that the first command lists. If the workbook is broken as well, the kinds of the repair are
on the list too. The `--list` file also holds the places to look at yourself. More is in [A workbook from Google
Sheets](#a-workbook-from-google-sheets).

To see what changed between two versions of a workbook, and to write a copy of the new version with the changes marked:

```bash
xlopt compare Budget-1.xlsx Budget-2.xlsx --lang en
xlopt compare Budget-1.xlsx Budget-2.xlsx --out "Budget-2 (changes).xlsx" --report changes.md --lang en
```

The command shows changed values and formulas, rows and columns that were added, removed or moved, and changes of sheets,
notes, merged cells and names. An inserted row does not make the rows below it changed. Cells that were only recalculated
are shown apart and do not count as edits. Of charts, images, PivotTables, macros, hyperlinks, protection,
headers and footers, rules and the like it says only that they changed. Every report also says what was not compared, such
as column widths and the look of charts.

- Both workbooks are only read. `.xlsx`, `.xlsm`, `.xltx` and `.xltm` will do; save an `.xlsb` in Excel as `.xlsx` first.
- In the copy that `--out` writes, the changes are marked in color, and the first sheet, “Changes”, lists them. Removed rows
  are only on that sheet. It also says how to remove the color and the notes. If nothing was edited, there is no copy.
- Changed cells and added or moved rows and columns of the copy have Excel notes. A cell that already has a note of
  its own keeps it and gets no second one. For a copy without notes, use `--no-notes`.
- If the new version is signed, the signature is not valid in the copy. If the workbook cannot be changed safely, there is
  no copy (code 73), but you can have the report without `--out`.
- `--formats` compares cell formatting too. `--key "Sheet!B"` names the column by which rows are matched, for example the
  one with item codes: it helps when the rows were sorted anew or are very much alike.
- Code 6 means that there are changes, code 0 that there are none.

**The report, the sheet “Changes” and the notes hold values, formulas and texts of both workbooks.** Look through them
before you send them to anyone.

To check a copy written by the program against the original file:

```bash
xlopt validate Book.xlsx Book.small.xlsx --lang en
```

`validate` is meant for copies written by SheetSlim. If you save the copy again in Excel, the command may find
many differences: Excel renumbers styles and shared strings. It does not compare `.xlsb` workbooks. Nor
does it compare formats that show nothing now, such as a number format of an empty cell: data entered there later may look
different.

A repaired copy differs from the original workbook on purpose, and the code is 6. The report of `xlopt repair` says what was
changed.

With `--removed-list <file>` the command also writes the list of removed names and links; an existing file is replaced
only with `--overwrite`.

**No command replaces an existing file without `--overwrite`:** not a copy of the workbook, not a report, not the list of
what was removed. It ends with code 73 before it begins to work. The same if the folder cannot be written to.

**If you interrupt a command** (Ctrl+C, closing the terminal window), no unfinished file is left. If the copy is already
written by then, it stays, and its report is still written.

**Who can open the copy.** The copy gets the permissions of the original file, never wider ones. The macOS mark of a file
from the Internet is carried over too. Access lists (ACL) and other attributes are not. If something could not be carried
over, `xlopt` warns you. The report and the list of what was removed are no more open than the workbook either: they hold
the names of its sheets.

If the workbook may not open in Excel, `optimize` warns you before it writes the copy. The exit code does not depend on it.

If the check refuses the copy (code 6), `optimize` names the possible cause and suggests what to run again: with
`--skip` and the named operation, or with `--only PKG-001`, that is, with recompression only. The command repeats
nothing by itself.

If the confirmation of an operation is not given, `optimize` just leaves the operation out. Code 5 appears when the
operation is named in `--only` or the workbook is signed.

Exit codes:

| Code | What it means |
| --- | --- |
| 0 | done; for `optimize`, also a dry run or “nothing to optimize” (there is no copy then); for `validate`, no differences; for `compare`, no edits |
| 2 | the file was rejected or could not be read; for `validate` and `compare`, it cannot be compared or the comparison is incomplete |
| 3 | `analyze`: one of the analysis modules ended with an error |
| 4 | `optimize`: a copy of this workbook cannot be written. `repair`, `adapt`: there is a cause that the app does not fix, or it does not change this format. `anonymize`: the copy cannot be made |
| 5 | a confirmation is needed, or `--accept` for `repair` and `adapt`; no copy was written |
| 6 | `optimize`, `repair`, `adapt`: the check failed, no copy was written; `validate` and `compare`: the workbooks differ |
| 64 | wrong arguments |
| 70 | internal error |
| 73 | the copy, the list or the report was not written: a file with this name already exists and `--overwrite` was not given; the original file was named, `--out` has a different extension from the original, or there was a disk error |
| 74 | `optimize`, `repair`, `adapt`, `anonymize`, `compare`: the copy is written, but the report or the list is not; `xlopt` says where the copy is |
| 130 | interrupted from the keyboard (Ctrl+C); 143 by SIGTERM, 129 by closing the terminal (SIGHUP) |

In scripts, check not only for code 0 but also that the copy exists: if there is nothing to reduce, no file is created.

There is also the `xlopt anonymize` command: a copy of the workbook with made-up data. **It is experimental** and does not
guarantee that none of your data is left in the copy. See the [README](../../README.md#anonymizing-xlopt-anonymize).

## Updates

The app does not check for updates itself. “SheetSlim → New Versions…” opens the releases page in the browser. When a
version is more than 60 days old, a line on the start screen reminds you; you can hide it until the next launch.

The panel in Excel is updated separately, see [The panel in Excel](#how-to-install-update-and-remove-the-panel).

## Questions and problems

**Why does Excel show a different Ctrl+End?**
Ctrl+End goes to the last cell that Excel considers used, including an empty one with a format. If such cells were removed,
Ctrl+End lands closer to the data. The data itself is still there. Checked in Excel for Mac.

**Why does Ctrl+End still go far past the data?**
Something is left there that the app did not remove: a cell with a
fill, a row with a set height, a column with a format, or an empty cell that the height of a row depends on. The reason
is usually given in “What stays as it is, and why”.

**Why is this operation not offered?**
Expand “What stays as it is, and why” below the cards. Common reasons:

- there is nothing to reduce: for example, the copy is already optimized;
- the empty cells belong to a table, a PivotTable, a merged range or data validation, or have a note or a hyperlink;
- the empty cells have visible fills or borders, or the height of rows depends on them;
- a formula reads cell formats through `CELL`, or the workbook has Excel 4.0 macros;
- the workbook holds too many ranges, rules or formulas, or has unusually large tags: reading has limits;
- the sheet is not in UTF-8 or has unexpected markup: usually only that sheet is skipped;
- the service records of the calculation order, the thumbnail or the printer settings are only called that in the file,
  but are another part;
- it is an `.xlsb` file: its sheets are neither checked nor changed;
- the name is used in the workbook, in a macro or a query, or it is a built-in name of Excel;
- a formula, a chart or a rule holds the external link, or a link that stays would get a new number in a place that is not
  edited;
- the sheet has no data: there is a separate operation for it;
- the list of styles is unusual, or a part that may name a style cannot be read;
- the file is available for analysis only.

**Why is an operation shown but not selected?**
It is marked “needs confirmation”: its risk is medium. Read the warning
and select it if you accept the consequence.

**Why did the file hardly get smaller?**
Look at the weight map. If the space is taken by images or by the data itself, there is almost nothing to reduce in this
version.

**Why did the copy get larger?**
This happens if the only operations selected are those that tidy up rather than save space: removal of formats, merging
of rules, removal of names. The plan says so before you save.

**The app says that the extension does not match the content.**
For example, a workbook with macros was renamed to `.xlsx`. Give it back the right extension (the app names it) and
open the file again.

**The file is rejected as damaged.**
Open it in Excel, agree to the repair, save a copy and open that copy here. SheetSlim does not repair a file when a part of
it cannot be read.

**The app says “We cannot repair this workbook”.**
There is at least one cause that it cannot fix, and with it Excel might not open the copy either. The screen says what is in
the way and what to do; more in [What you can try yourself](#what-you-can-try-yourself).

**I opened a workbook from Finder, and it appeared in another window.**
This is on purpose: the earlier window has work that you began. Nothing is lost; use the “Window” menu to switch.

**The PDF does not have the whole report.**
It is longer than 20,000 lines or about 6 MB of text. Save it as Markdown or JSON: “File → Export Report”.

**The repaired copy did not open in Excel.**
There is a cause that the app does not know of. Let Excel repair the copy and compare the result with the original workbook.
Tell us what Excel said: this is how the app learns of new causes.

**Excel offers to repair the optimized copy.**
For a repaired copy, see the answer above. Otherwise check whether the original workbook opens: if the app said that [it
may not open](#the-workbook-may-not-open-in-excel), the cause is in it. If it opens, do not use the copy, and tell us.
The original file has not changed.

**How do I report a problem?**
Write to [Issues](https://github.com/qhv7jb7n7v-design/sheetslim/issues): the versions of macOS and SheetSlim,
what you did and what you saw. If it is about the panel: the versions of Excel and of macOS or Windows. The page is public: do not attach work files or reports with names that must not be shown.
