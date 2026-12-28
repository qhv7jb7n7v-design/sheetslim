#!/usr/bin/env python3
"""String Catalogs → Swift tables (design 1.5 §3): Command Line Tools have no xcstringstool.

    python3 -I Tools/strings.py generate   rewrite Sources/XLReport/Generated/Strings.swift
                                           and Sources/XLApp/Generated/UIKey.swift,
                                           and the words of the Excel pane (below)
    python3 -I Tools/strings.py check      fail if one of them is stale or a catalog is incomplete

All of Localization/*.xcstrings make one set of tables, so a key lives in one catalog only. The keys `ui.*`
(design 1.7 §4) also become the cases of `UIKey`. App/Sources/InfoPlist.xcstrings is compiled by Xcode; here it
is only checked for both languages.

Supported: a plain string with %1$@ / %1$lld / %%, and plural variations of such strings (the runtime picks the
form by the first integer argument). Everything else is refused.

The Excel pane (designs 9.1 and 9.2) has two catalogs of its own, with keys `panel.*`; the tables of the app know
nothing of them.

    Panel.xcstrings          what the page says itself
    Report-Panel.xcstrings   what the core says to the page: problems, refusals, what was not checked, what is different
    → Sources/XLReport/Generated/PanelStrings.swift   both, for the core
    → Addin/src/pane/strings.js                       the first one and PANEL_SHARED, for the page

The arguments of the page have names: the comment of a key in Panel.xcstrings lists them ("Arguments: before, after"),
and `%1$@` becomes `{before}`. `check` also fails if a finding, a refusal or another code the pane can meet has no
words.
"""

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CATALOGS = ROOT / "Localization"
OUTPUT = ROOT / "Sources/XLReport/Generated/Strings.swift"
UI_OUTPUT = ROOT / "Sources/XLApp/Generated/UIKey.swift"
INFO_PLIST = ROOT / "App/Sources/InfoPlist.xcstrings"
PANEL_WORDS = CATALOGS / "Panel.xcstrings"
PANEL_REPORT = CATALOGS / "Report-Panel.xcstrings"
PANEL_OUTPUT = ROOT / "Sources/XLReport/Generated/PanelStrings.swift"
PANEL_SCRIPT = ROOT / "Addin/src/pane/strings.js"
PANEL_PREFIX = "panel."
UI_PREFIX = "ui."
UI_KEY = re.compile(r"ui(\.[A-Za-z][A-Za-z0-9]*)(\.[A-Za-z0-9]+)*")
SWIFT_KEYWORDS = frozenset(
    "Any Self Type as associatedtype break case catch class continue default defer deinit do else enum extension "
    "fallthrough false fileprivate for func guard if import in init inout internal is let nil open operator private "
    "protocol public repeat rethrows return self static struct subscript super switch throw throws true try "
    "typealias var where while".split())
PLURAL_FORMS = {"en": ["one", "other"], "ru": ["one", "few", "many", "other"]}
PLACEHOLDER = re.compile(r"%(?:%|(\d+)\$(lld|@))")

# Words of the app the page uses as they are, with the names of their arguments (design 9.2, section 5).
PANEL_SHARED = {
    "ui.simple.next": [], "ui.simple.back": [], "ui.simple.step.spoken": ["step", "total", "name"],
    "ui.optimize.progress.cancel": [], "ui.simple.q.faster": [], "ui.simple.more": [], "ui.simple.cleaned.names": [],
    "ui.simple.cleaned.styles": [], "ui.simple.cleaned.rows": [],
    "ui.simple.cleaned.spoken": ["name", "before", "after", "removed"], "ui.simple.q.names.fixes": [],
    "ui.simple.q.plainNames.text": [],
    "ui.optimize.op.pkg001.title": [], "ui.optimize.op.meta001PrinterSettings.title": [],
    "ui.optimize.op.range003.title": [], "ui.optimize.op.style002.title": [],
}

# Codes of the core and of the page that the catalogs do not list by themselves. A new case of one of these types needs
# a line here; the key may be shared or have another name than the code.
PANEL_CODES = {
    "Health (design 9.1, section 3)": {
        "healthy": "panel.health.good", "canHeal": "panel.health.title", "attention": "panel.health.look",
        "onlyApp": "panel.health.program", "refused": "panel.health.protected"},
    "Opening": {"namesToBlame": "panel.opening.names", "otherReasons": "panel.opening.other"},
    "CheckResult": {
        "asPlanned": "panel.result.same", "recalculated": "panel.result.recalc", "partlyDone": "panel.half.title",
        "different": "panel.differs.title", "failed": "panel.unchecked.title"},
    "HealListError": {
        "unsupportedPlan": "panel.refused.unsupportedPlan", "unreadable": "panel.refused.unreadable",
        "countsDiffer": "panel.refused.countsDiffer", "stylesInUse": "panel.refused.stylesInUse",
        "cancelled": "panel.stopped"},
    "HealDifference.Kind": {kind: f"panel.difference.{kind}" for kind in (
        "value formula result format cells emptyLook emptyCells rowHeight rowFormat rowOther column "
        "conditionalFormatting sheetOther nameRemoved nameAdded nameChanged nameInUse styleRemoved styleAdded "
        "styleChanged styleInUse styleSheet sheetList externalLink workbookOther partRemoved partAdded partChanged "
        "contentType relationship").split()},
    "macros and styles": {"STYLE-003.vba": "panel.warning.vbaStyles"},
    "WriteConfirmation": {"signedPackage": "panel.warning.signedPackage"},
    "refusal before a clean-up": {
        code: f"panel.stop.{code}.title" for code in (
            "readOnly", "old", "changed", "editing", "busy", "running", "memory", "failed")},
    "a clean-up that stopped before the styles": {
        "person": "panel.stopped.text", "editing": "panel.stopped.textEditing", "live": "panel.stopped.textLive",
        "protected": "panel.stopped.textProtected", "otherBook": "panel.stopped.textOther",
        "readOnly": "panel.stopped.textReadOnly", "undone": "panel.stopped.textUndone",
        "editingLate": "panel.stopped.textStyles", "undoneLate": "panel.stopped.textUndoneLate",
        "unsure": "panel.stopped.textUnsure"},
    "failure of the page": {
        code: f"panel.no.{code}.title" for code in ("format", "network", "busy", "memory", "unread", "old")},
}

# Findings the pane says nothing about, or says in words of its own (`panel.warning.*`, `panel.rejected.*`).
PANEL_SILENT = frozenset(
    "A-02.dialogSheetsPresent A-02.hiddenDefinedNames A-02.macroSheetsPresent A-02.manyDxfs "
    "A-02.pivotCacheWithoutPivotTable A-02.vbaPresentAffectsNames A-03.unreferencedImageRelationship "
    "A-04.styleOverview A-06.activeXBinary A-06.powerQuery A-06.vba F-01.addIn F-01.formatRejected F-01.signedPackage "
    "NAME-001.activeXBinary NAME-001.indirect NAME-001.nothingUnused NAME-001.powerQuery NAME-001.vba "
    "RANGE-001.keptProtected RANGE-001.keptVisible RANGE-001.noDataCleared RANGE-002.keptProtected "
    "RANGE-002.keptVisible STYLE-003.noStyleSheet STYLE-003.unusedNamedStyles STYLE-003.vba moduleFailed".split())
# They stand next to the words for codes, under the same prefixes.
PANEL_FRAMES = frozenset(
    ["panel.unchecked.title", "panel.unchecked.text", "panel.refused.title", "panel.difference.line"])
# Texts of a finding whose code is another one (`GoogleSheetsAnalyzer`); the rest begin with the code of theirs.
PANEL_FORMS = {
    "GSHEET-001.googleFunctions": "GSHEET-001.unknownFunctions",
    "GSHEET-001.unknownInPlaces": "GSHEET-001.unknownFunctions",
}
# Operations only the app has: what they leave alone is of no use in the pane.
PANEL_SILENT_MODULES = frozenset(["LINK-001", "META-001", "PKG-001", "PKG-003", "STYLE-002"])
# Not read, so nobody may say "the workbook is healthy" (design 9.1, section 3).
UNREAD = re.compile(r"\.(\w+Unreadable|unreadable\w*|limitExceeded)$")
# Advice for a file that lies on a disk. In the pane the workbook is open in Excel, and there is no copy.
NOT_IN_PANEL = {
    "ru": re.compile(
        "программе, (где|из которой)|Откройте книгу в Excel|подтверждение|чтобы Excel|копию в Excel|анализ"),
    "en": re.compile(
        "program (that made|it came)|Open the workbook in Excel|confirmation|[Ll]et Excel|copy in Excel|analysis"),
}
# A shortcut or the name of a file manager holds for one system: such keys come in pairs.
ONE_SYSTEM = re.compile(r"⌘|Ctrl|Finder|Проводник|File Explorer")
PANEL_PAIRS = {
    "panel.keys.undo.mac": "panel.keys.undo.other", "panel.keys.save.mac": "panel.keys.save.other",
    "panel.found.whySize": "panel.found.whySizeOther",
}


class CatalogError(Exception):
    pass


def placeholders(value, where):
    if "%" in PLACEHOLDER.sub("", value):
        raise CatalogError(f"{where}: only %N$@, %N$lld and %% are supported")
    return {(int(number), kind) for number, kind in PLACEHOLDER.findall(value) if number}


def unit(node, where):
    if set(node) != {"stringUnit"}:
        raise CatalogError(f"{where}: unsupported form {sorted(node)}")
    string = node["stringUnit"]
    if string.get("state") != "translated":
        raise CatalogError(f"{where}: state is not 'translated'")
    if not string.get("value"):
        raise CatalogError(f"{where}: empty value")
    return string["value"]


def localization(node, language, where):
    """Returns (entry, placeholders); an entry is a string or a dict of plural forms."""
    if "variations" not in node:
        value = unit(node, where)
        return value, placeholders(value, where)
    if set(node) != {"variations"} or set(node["variations"]) != {"plural"}:
        raise CatalogError(f"{where}: only plural variations are supported")
    forms = node["variations"]["plural"]
    if set(forms) != set(PLURAL_FORMS[language]):
        raise CatalogError(f"{where}: plural forms must be {PLURAL_FORMS[language]}")
    values = {form: unit(child, f"{where}.{form}") for form, child in forms.items()}
    used = set()
    for form, value in values.items():
        used |= placeholders(value, f"{where}.{form}")
    if not any(kind == "lld" for _, kind in used):
        raise CatalogError(f"{where}: a plural needs an integer placeholder")
    return values, used


def unique_names(pairs):
    """json.loads would silently keep the last of two equal keys."""
    result = {}
    for name, value in pairs:
        if name in result:
            raise CatalogError(f"the key '{name}' is written twice")
        result[name] = value
    return result


def read_catalog(path, tables):
    """Adds the strings of one catalog to the tables; a key that is already there is an error."""
    try:
        catalog = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=unique_names)
    except CatalogError as error:
        raise CatalogError(f"{path.name}: {error}") from None
    if catalog.get("sourceLanguage") != "en":
        raise CatalogError(f"{path.name}: sourceLanguage must be 'en'")
    for key, record in catalog["strings"].items():
        where = f"{path.name}: {key}"
        localizations = record.get("localizations", {})
        if set(localizations) != set(PLURAL_FORMS):
            raise CatalogError(f"{where}: needs exactly {sorted(PLURAL_FORMS)}")
        used = {}
        for language, node in localizations.items():
            if key in tables[language]:
                raise CatalogError(f"{where}: the key is in two catalogs")
            tables[language][key], used[language] = localization(node, language, f"{where} [{language}]")
        if used["en"] != used["ru"]:
            raise CatalogError(f"{where}: en and ru use different placeholders")


def load():
    tables = {language: {} for language in PLURAL_FORMS}
    for path in sorted(CATALOGS.glob("*.xcstrings")):
        if path not in (PANEL_WORDS, PANEL_REPORT):
            read_catalog(path, tables)
    # its own namespace: the keys are those of Info.plist
    read_catalog(INFO_PLIST, {language: {} for language in PLURAL_FORMS})
    return tables


def case_name(key):
    """ui.analyze.cancel → analyzeCancel"""
    if not UI_KEY.fullmatch(key):
        raise CatalogError(f"{key}: a UI key is 'ui.' and dot-separated words of latin letters and digits")
    words = key[len(UI_PREFIX):].split(".")
    name = words[0][0].lower() + words[0][1:] + "".join(word[0].upper() + word[1:] for word in words[1:])
    return f"`{name}`" if name in SWIFT_KEYWORDS else name


def render_ui_keys(tables):
    names = {}
    for key in sorted(tables["en"]):
        if not key.startswith(UI_PREFIX):
            continue
        name = case_name(key)
        if name in names:
            raise CatalogError(f"{names[name]} and {key}: both give the case {name} of UIKey")
        names[name] = key
    if not names:
        raise CatalogError("no 'ui.' keys: UIKey would have no cases")
    lines = [
        "// swift-format-ignore-file",
        "// Generated by Tools/strings.py from the `ui.*` keys of Localization/*.xcstrings. Do not edit.",
        "",
        "/// Keys of the interface texts (design 1.7 §4): a misspelled key does not compile.",
        "public enum UIKey: String, CaseIterable, Sendable {",
    ]
    lines += [f"    case {name} = {literal(key)}" for name, key in names.items()]
    lines.append("}")
    return "\n".join(lines) + "\n"


def literal(value):
    escapes = {"\\": "\\\\", '"': '\\"', "\n": "\\n", "\t": "\\t", "\r": "\\r"}
    return '"' + "".join(
        escapes.get(c) or (f"\\u{{{ord(c):X}}}" if ord(c) < 0x20 or ord(c) == 0x7F else c) for c in value) + '"'


def render(tables):
    lines = [
        "// swift-format-ignore-file",
        "// Generated by Tools/strings.py from Localization/*.xcstrings. Do not edit.",
        "",
        "enum CatalogEntry: Sendable {",
        "    case text(String)",
        "    case plural([String: String])",
        "}",
        "",
        "enum GeneratedStrings {",
    ]
    return "\n".join(lines + table_lines(tables)) + "\n"


def render_panel(panel):
    lines = [
        "// swift-format-ignore-file",
        "// Generated by Tools/strings.py from Localization/Panel.xcstrings and Report-Panel.xcstrings. Do not edit.",
        "",
        "/// The words of the pane in Excel (designs 9.1 and 9.2).",
        "enum GeneratedPanelStrings {",
    ]
    return "\n".join(lines + table_lines(panel)) + "\n"


def table_lines(tables):
    lines = []
    for language in sorted(tables):
        lines.append(f"    static let {language}: [String: CatalogEntry] = [")
        for key, entry in sorted(tables[language].items()):
            if isinstance(entry, str):
                lines.append(f"        {literal(key)}: .text({literal(entry)}),")
            else:
                plural = ", ".join(f"{literal(f)}: {literal(entry[f])}" for f in PLURAL_FORMS[language])
                lines.append(f"        {literal(key)}: .plural([{plural}]),")
        lines.append("    ]")
    return lines + ["}"]


def forms(entry):
    return [entry] if isinstance(entry, str) else list(entry.values())


def argument_names(path):
    """The names of the arguments of each key: "Arguments: before, after" in its comment."""
    names = {}
    for key, record in json.loads(path.read_text(encoding="utf-8"))["strings"].items():
        used = {int(number) for node in record["localizations"].values()
                for number, _ in PLACEHOLDER.findall(json.dumps(node)) if number}
        comment = record.get("comment", "")
        names[key] = comment.removeprefix("Arguments: ").split(", ") if comment.startswith("Arguments: ") else []
        if used != set(range(1, len(names[key]) + 1)) or len(set(names[key])) != len(names[key]) \
                or not all(re.fullmatch("[a-z][A-Za-z]*", name) for name in names[key]):
            raise CatalogError(f"{path.name}: {key}: the comment must name each argument once: 'Arguments: a, b'")
    return names


def check_panel_texts(panel):
    for language, table in panel.items():
        for key, entry in table.items():
            where = f"{key} [{language}]"
            if not key.startswith(PANEL_PREFIX):
                raise CatalogError(f"{where}: a key of the pane begins with '{PANEL_PREFIX}'")
            text = "\n".join(forms(entry))
            if re.search("[<>&{}]", text):
                raise CatalogError(f"{where}: the pane shows plain text, no markup and no braces")
            if ONE_SYSTEM.search(text) and key not in PANEL_PAIRS and key not in PANEL_PAIRS.values():
                raise CatalogError(f"{where}: holds for one system only, take an argument or a pair of keys")
    for pair in PANEL_PAIRS.items():
        for key in pair:
            if key not in panel["en"]:
                raise CatalogError(f"{key}: the pane needs it, each system has its own")


def check_panel_codes(tables, panel):
    """Every code the pane can meet has words, and every word for a code has a code."""
    known, words = tables["en"], panel["en"]
    expected = {}  # key → what needs it

    def need(key, reason):
        expected.setdefault(key, reason)

    problems = {key[len("problem."):-len(".why")] for key in known
                if key.startswith("problem.") and key.endswith(".why")}
    for code in problems:
        need(f"panel.problem.{code}.title", f"problem {code}")
        if f"problem.{code}.whyMinor" in known:
            need(f"panel.problem.{code}.titleMinor", f"the harmless form of {code}")
    optional = set()
    for key in known:
        if not key.startswith("problem.") or key[len("problem."):].rsplit(".", 1)[0] not in problems:
            continue
        own = "panel." + key
        optional.add(own)
        for language, pattern in NOT_IN_PANEL.items():
            if pattern.search("\n".join(forms(panel[language].get(own) or tables[language][key]))):
                raise CatalogError(f"{own}: the pane needs words of its own, these speak of a file on a disk")

    for key in known:
        if not key.startswith("finding."):
            continue
        code = key[len("finding."):]
        code = PANEL_FORMS.get(code, code)
        module = code.split(".")[0]
        if re.fullmatch(r"[A-Z]+-\d+", module) and not module.startswith("F-"):
            need(f"panel.unchecked.module.{module}", f"a failure of {module}")
        if module in PANEL_SILENT_MODULES or code in PANEL_SILENT:
            optional.add(f"panel.problem.{code}.title")
            continue
        is_problem = any(code.startswith(problem) for problem in problems)
        if UNREAD.search(code) or f"panel.unchecked.{code}" in words:
            need(f"panel.unchecked.{code}", f"finding {code}")
        elif not is_problem:
            for form in ("title", "why", "advice"):
                need(f"panel.problem.{code}.{form}", f"finding {code} (or put it into PANEL_SILENT)")

    for prefix, own in (("md.rejection.", "panel.rejected."), ("md.warning.", "panel.warning.")):
        for key in known:
            if key.startswith(prefix):
                need(own + key[len(prefix):], key)
    for kind, codes in PANEL_CODES.items():
        for code, key in codes.items():
            need(key, f"{kind}: {code}")

    missing = [f"{key} ({reason})" for key, reason in sorted(expected.items()) if key not in words]
    if missing:
        raise CatalogError("the pane has no words for: " + "; ".join(missing))
    coded = re.compile(r"panel\.(problem|unchecked|rejected|warning|difference|refused)\.")
    spare = [key for key in sorted(words)
             if coded.match(key) and key not in expected and key not in optional and key not in PANEL_FRAMES]
    if spare:
        raise CatalogError("words for codes nobody knows: " + ", ".join(spare))


def load_panel(tables):
    """The words of the pane and the names of the arguments; None if the repository has no pane."""
    if not PANEL_WORDS.exists() and not PANEL_REPORT.exists():
        if PANEL_OUTPUT.exists() or PANEL_SCRIPT.exists():
            raise CatalogError(f"{PANEL_WORDS.name} and {PANEL_REPORT.name} are gone")
        return None
    page = {language: {} for language in PLURAL_FORMS}
    read_catalog(PANEL_WORDS, page)
    panel = {language: dict(table) for language, table in page.items()}
    read_catalog(PANEL_REPORT, panel)
    twice = sorted(set(panel["en"]) & set(tables["en"]))
    if twice:
        raise CatalogError(f"{twice[0]}: the key is in two catalogs")
    check_panel_texts(panel)
    check_panel_codes(tables, panel)
    names = argument_names(PANEL_WORDS)
    for key, arguments in PANEL_SHARED.items():
        for language, table in tables.items():
            if key not in table:
                raise CatalogError(f"{key}: the pane uses it, and there is no such key")
            page[language][key] = table[key]
            used = {int(number) for form in forms(table[key]) for number, _ in PLACEHOLDER.findall(form) if number}
            if used != set(range(1, len(arguments) + 1)):
                raise CatalogError(f"{key}: its arguments are not those of PANEL_SHARED")
        names[key] = arguments
    return panel, page, names


SCRIPT_HEAD = """\
// Generated by Tools/strings.py from Localization/Panel.xcstrings. Do not edit.
//
// Plain text, never markup: show it with `textContent`. `{name}` is an argument. A text with plural forms is an object:
// `by` names the argument that chooses the form.

/** @typedef {string | {by: string, one: string, few?: string, many?: string, other: string}} Words */

"""

SCRIPT_TAIL = """
/** The language of the pane: Russian in a Russian Excel, or else English. @param {string} locale */
export function languageOf(locale) {
  return /^ru([-_]|$)/i.test(locale) ? 'ru' : 'en';
}

/** Numbers are written as the app writes them (`Localizer`), whatever the settings of the system are. */
const RULES = {
  en: {
    group: ',', point: '.', units: ['B', 'KB', 'MB', 'GB'],
    form: (n) => (n === 1 ? 'one' : 'other'),
  },
  ru: {
    group: '\\u00a0', point: ',', units: ['Б', 'КБ', 'МБ', 'ГБ'],
    form: (n) => {
      if (n % 10 === 1 && n % 100 !== 11) return 'one';
      return n % 10 >= 2 && n % 10 <= 4 && (n % 100 < 12 || n % 100 > 14) ? 'few' : 'many';
    },
  },
};

/** @param {'en' | 'ru'} language */
export function wording(language) {
  const table = STRINGS[language];
  const rules = RULES[language];

  /** 18400 → "18,400". @param {number} value a whole number */
  function number(value) {
    if (!Number.isSafeInteger(value)) throw new TypeError(`not a whole number: ${value}`);
    return String(value).replace(/\\B(?=(\\d{3})+$)/g, rules.group);
  }

  /** 3100000 → "3.1 MB", 20000000 → "20 MB". @param {number} bytes */
  function size(bytes) {
    if (bytes < 1000) return `${number(bytes)}\\u00a0${rules.units[0]}`;
    let unit = 1;
    let tenths = Math.round(bytes / 100);
    while (tenths >= 10000 && unit < rules.units.length - 1) {
      unit += 1;
      tenths = Math.round(bytes / (1000 ** unit / 10));
    }
    const whole = number(Math.floor(tenths / 10));
    return `${whole}${tenths % 10 === 0 ? '' : rules.point + (tenths % 10)}\\u00a0${rules.units[unit]}`;
  }

  /**
   * Numbers among `values` get their separators here; texts go in as they are. An unknown key, a value that is missing
   * and a value the text has no place for are mistakes of the page.
   * @param {string} key
   * @param {Record<string, string | number>} [values]
   */
  function text(key, values = {}) {
    if (!Object.hasOwn(table, key)) throw new RangeError(`no text: ${key}`);
    const words = table[key];
    let template = words;
    if (typeof words !== 'string') {
      if (typeof values[words.by] !== 'number') throw new TypeError(`${key}: ${words.by} must be a number`);
      template = words[rules.form(values[words.by])];
    }
    const used = new Set();
    const result = template.replace(/\\{(\\w+)\\}/g, (_, name) => {
      if (!Object.hasOwn(values, name)) throw new TypeError(`${key}: no value for ${name}`);
      used.add(name);
      return typeof values[name] === 'number' ? number(values[name]) : String(values[name]);
    });
    for (const name of Object.keys(values)) {
      if (!used.has(name)) throw new TypeError(`${key}: nowhere to put ${name}`);
    }
    return result;
  }

  return Object.freeze({ language, text, number, size });
}
"""


def render_panel_script(page, names):
    def named(key, value):
        return PLACEHOLDER.sub(lambda m: "{" + names[key][int(m[1]) - 1] + "}" if m[1] else "%", value)

    def quoted(value):
        # valid in a script as well as in JSON
        return json.dumps(value, ensure_ascii=False).replace("\u2028", "\\u2028").replace("\u2029", "\\u2029")

    lines = ["/** @type {Readonly<Record<'en' | 'ru', Readonly<Record<string, Words>>>>} */",
             "export const STRINGS = Object.freeze({"]
    for language in sorted(page):
        lines.append(f"  {language}: Object.freeze({{")
        for key, entry in sorted(page[language].items()):
            if isinstance(entry, str):
                lines.append(f"    {quoted(key)}: {quoted(named(key, entry))},")
                continue
            found = PLACEHOLDER.findall(" ".join(forms(entry)))
            by = min(int(number) for number, kind in found if kind == "lld")
            words = "".join(f", {form}: {quoted(named(key, entry[form]))}" for form in PLURAL_FORMS[language])
            lines.append(f"    {quoted(key)}: Object.freeze({{by: {quoted(names[key][by - 1])}{words}}}),")
        lines.append("  }),")
    lines.append("});")
    return SCRIPT_HEAD + "\n".join(lines) + "\n" + SCRIPT_TAIL


def main(arguments):
    if arguments not in (["generate"], ["check"]):
        print(__doc__, file=sys.stderr)
        return 64
    try:
        tables = load()
        outputs = {OUTPUT: render(tables), UI_OUTPUT: render_ui_keys(tables)}
        panel = load_panel(tables)
        if panel is not None:
            words, page, names = panel
            outputs |= {PANEL_OUTPUT: render_panel(words), PANEL_SCRIPT: render_panel_script(page, names)}
    except (CatalogError, OSError, KeyError, ValueError) as error:
        print(f"strings: {error}", file=sys.stderr)
        return 1
    if arguments == ["generate"]:
        for path, text in outputs.items():
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text, encoding="utf-8")
        return 0
    stale = [path.name for path, text in outputs.items()
             if not path.exists() or path.read_text(encoding="utf-8") != text]
    if stale:
        print(f"strings: {', '.join(stale)} is stale, run: python3 -I Tools/strings.py generate", file=sys.stderr)
        return 1
    print(f"String catalogs are complete, {', '.join(path.name for path in outputs)} are up to date.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
