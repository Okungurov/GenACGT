#!/usr/bin/python3 -I
"""GenACGT's texts in other languages: Localization/<language>.strings, one file a language, the English text as the key.

  texts.py list             every text of the code that a window, a menu, or a document may show
  texts.py new <language>   those the language has no translation of
  texts.py check            keys no text of the code gives any more, keys a language lacks, places that do not fit
  texts.py build <folder> [source]
                            writes <language>.lproj into the folder (build.sh: the app's Contents/Resources); with one source file
                            of the code, only its texts (the Live Activity, a bundle of its own)

A key is the text as the code writes it, with %@ for each value put into it ("Index %@"), or %lld where SwiftUI is handed a whole
number. A translation names the values by their order, "%2$@: %1$@", and bends to a number so: {1:# file|# files}, the forms in the
order of the language's own plural rules (FORMS), # the number. Localization/not-shown.txt lists the keys that look like texts and
are none (a word compared, a line of a log). How GenACGT finds a text: Sources/GenACGTKit/Said.swift.
"""
import glob, os, plistlib, re, sys

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FOLDER = os.path.join(HERE, "Localization")
# The plural forms a translation gives, by the language's rules in macOS (CLDR). Whole numbers only: the form a language keeps for
# fractions ("other" of Russian and Polish) takes the "few" one.
FORMS = {"ru": ["one", "few", "many"], "pl": ["one", "few", "many"], "ar": ["one", "two", "few", "many", "other"], "he": ["one", "two", "other"],
         **{one: ["other"] for one in ("ja", "ko", "zh-Hans", "zh-Hant")}}
# Files whose texts nobody reads in a window.
OUT = {"SelfTest", "SeedData", "Snapshot", "DockReader", "SwitchMemoryTest", "SyntheticGenome", "Said", "PhoneNotifier"}
ARG = object()

# MARK: Swift's string literals

def literal(s, i):
    """The literal that starts at s[i]: (its parts, the place after it). A part is a text or (code, the literals inside it)."""
    hashes = 0
    while s[i] == "#": hashes += 1; i += 1
    many = s.startswith('"""', i); quote = '"""' if many else '"'; end = quote + "#" * hashes; esc = "\\" + "#" * hashes
    i += len(quote); parts, text = [], ""
    while not s.startswith(end, i):
        if i >= len(s) or (s[i] == "\n" and not many): raise ValueError
        if s.startswith(esc, i):
            i += len(esc); c = s[i]
            if c == "(":
                start = i + 1; i += 1; depth = 1; inside = []
                while depth:
                    if s[i] == '"': inner, i = literal(s, i); inside.append(inner); continue
                    depth += {"(": 1, ")": -1}.get(s[i], 0); i += 1
                parts += [text, (s[start:i - 1], inside)]; text = ""; continue
            if c == "u": close = s.index("}", i); text += chr(int(s[i + 2:close], 16)); i = close + 1; continue
            if c == "\n": i += 1; text += "\0"; continue  # a line of the code, not of the text
            text += {"n": "\n", "t": "\t", "r": "\r", "0": ""}.get(c, c); i += 1; continue
        text += s[i]; i += 1
    parts.append(text)
    if many:  # the last line's margin goes from every line
        margin = parts[-1].rsplit("\n", 1)[-1]
        parts = [re.sub("([\n\0])" + re.escape(margin), r"\1", p) if isinstance(p, str) else p for p in parts]
        parts[0] = parts[0].split("\n", 1)[-1]; parts[-1] = parts[-1].rsplit("\n", 1)[0]
    return [p.replace("\0", "") if isinstance(p, str) else p for p in parts], i + len(end)

def term(s, i):
    """The value between two pluses ("a" + (b ? "c" : "") + "d") as a part, and the place after it."""
    start = i; depth = 0; inside = []
    while i < len(s):
        c = s[i]
        if c == '"': inner, i = literal(s, i); inside.append(inner); continue
        if c in "([{": depth += 1
        elif c in ")]}":
            if depth == 0: break
            depth -= 1
        elif depth == 0 and (c in ",;" or (c in "+?:&|<>=" and s[i - 1] == " ") or (c == "\n" and not re.match(r"\s*[.+]", s[i:i + 200]))): break
        i += 1
    code = s[start:i].strip()
    if code.startswith("(") and code.endswith(")"): code = code[1:-1]
    return (code, inside), i

def literals(s):
    """(place, the place after, parts) of every text of a file; what is added to it with + is a part of it."""
    i = 0; code = 0  # where the code since the last text begins
    while i < len(s):
        if s.startswith("//", i): i = s.find("\n", i); i = len(s) if i < 0 else i; continue
        if s.startswith("/*", i): i = s.find("*/", i) + 2; continue
        if s[i] == '"' or (s[i] == "#" and re.match(r'#+"', s[i:i + 5])):
            place = i
            try:
                parts, i = literal(s, i)
                if re.search(r"[\w)\]]\s*\+\s*$", s[code:place]): parts = ["", ("", [])] + parts
                while True:
                    plus = re.match(r"\s*\+\s*", s[i:i + 300])
                    if not plus: break
                    i += plus.end()
                    if s[i] == '"': more, i = literal(s, i); parts = parts[:-1] + [parts[-1] + more[0]] + more[1:]
                    else: more, i = term(s, i); parts += [more, ""]
            except (ValueError, IndexError): i = place + 1; continue
            yield place, i, parts
            code = i; continue
        i += 1

# MARK: Keys

def key_of(parts):
    """The key of a literal's parts (texts and ARGs): values side by side are one."""
    out = []
    for p in parts:
        if p is ARG:
            if out and out[-1] is ARG: continue
            out.append(ARG)
        elif p: 
            if out and out[-1] is not ARG: out[-1] += p
            else: out.append(p)
    values = any(p is ARG for p in out)
    return "".join("%@" if p is ARG else p.replace("%", "%%") if values else p for p in out).strip()

def keys(parts, before="", after=""):
    """(key, the key it is a form of) of a literal and of those inside it."""
    options = []
    for p in parts:
        if isinstance(p, str): options.append([p]); continue
        code, inside = p
        plain = [q[0] for q in inside if len(q) == 1]
        either = re.fullmatch(r'(.+?)\s\?\s"[^"]*"\s:\s"[^"]*"', code, re.S)
        if either and len(inside) == 2 and len(plain) == 2:
            options.append([plain[1], plain[0]] if re.search(r"== 1$", either[1]) else plain)
            if re.search(r"== 1$", either[1]): options[-1].append(None)
        else:
            options.append([ARG, ""] if "" in plain else [ARG])
            for q in inside: yield from keys(q)
    total = 1
    for o in options: total *= len([x for x in o if x is not None])
    if total > 12: options = [[o[0]] if o[0] is ARG or None in o or len(o) == 1 else [ARG] for o in options]
    def walk(rest, made, main):
        """`made`: the parts of this form; `main`: those of the text it is a form of ("1 file" of "3 files")."""
        if not rest: yield key_of(made), (key_of(main) if main != made else None); return
        forms = [x for x in rest[0] if x is not None]; bends = None in rest[0] or forms[0] is ARG
        for x in forms: yield from walk(rest[1:], made + [x], main + [forms[0] if bends else x])
    yield from walk(options, [], [])

SKIP = re.compile(r"""((log|logger|Log\.\w+)\.(notice|info|error|debug|warning|fault)|\btrace|fatalError|preconditionFailure|assertionFailure|AppStorage|\blog
 |(hasPrefix|hasSuffix|contains|firstRange|range|split|separatedBy|components|replacingOccurrences|Regex)\((of:\ ?|separatedBy:\ ?|separator:\ ?)?
 |(prepare|exec|execute|query|sql)\(\s*)\(?$|[!=]=\ ?$|(systemImage|systemName|verbatim|forKey|appending\(path|ofType|forResource|withExtension|named|environment|label:\ "com|sql|separator|\bid|minimumLength):\ ?$|\[$|precondition\(.*,\ $
 |replacingOccurrences\(of:\ "[^"]*",\ with:\ $|\bcase\ \w+\ =\ $""", re.X)

def shows(key):
    bare = re.sub(r"%(?:@|lld|%)", " ", key)
    if not re.search(r"[A-Za-z]{2,}", bare) or not re.search(r"[a-z]{2,}", bare): return False
    if "<" in bare and re.search(r"</?\w+[ />]", bare): return False  # XML
    return not re.fullmatch(r"[\w./:%@=\-+*?|,]*", key.strip()) or bool(re.fullmatch(r"[A-Z][a-z]{2,}", key.strip()))

def numbers(key):
    """String(format:)'s own places are values like any other: "at %.1fx" is "at %@x"."""
    return re.sub(r"%%|%(?:\.\d)?[fd]", lambda m: m[0] if m[0] == "%%" else "%@", key)

def code_keys(every=False, source=None):
    """key: (its places in the code, the key it is a form of)"""
    found = {}
    files = [source] if source else sorted(glob.glob(HERE + "/Sources/GenACGT/**/*.swift", recursive=True)) + sorted(glob.glob(HERE + "/Sources/GenACGTKit/**/*.swift", recursive=True))
    for f in files + ([] if source else [HERE + "/LiveActivity/GenACGTLive.swift"]):
        name = os.path.basename(f)[:-6]
        if name in OUT: continue
        s = open(f).read()
        for place, end, parts in literals(s):
            start = s.rfind("\n", 0, place) + 1; before = s[start:place]
            if not every:
                if SKIP.search(before): continue
                if re.match(r"\s*case\b", before) and s[end:end + 1] in (",", ":") and "(" not in before: continue
            for key, main in keys(parts):
                key, main = numbers(key), main and numbers(main)
                if not every and not shows(key): continue
                spot = found.setdefault(key, [[], main])
                spot[0].append((name, s.count("\n", 0, place) + 1, before.strip()[-60:]))
                if main is None: spot[1] = None
    return found

# MARK: A language's file

def unquote(t): return re.sub(r"\\(.)", lambda m: {"n": "\n", "t": "\t"}.get(m[1], m[1]), t, flags=re.S)
def quote(t): return '"' + t.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n").replace("\t", "\\t") + '"'

def read(language):
    path = f"{FOLDER}/{language}.strings"
    if not os.path.exists(path): return {}
    return {unquote(m[1]): unquote(m[2]) for m in re.finditer(r'^"((?:[^"\\]|\\.)*)" = "((?:[^"\\]|\\.)*)";$', open(path).read(), re.M | re.S)}

def languages(): return sorted(os.path.basename(p)[:-8] for p in glob.glob(FOLDER + "/*.strings"))
def bare(key): return key.replace("%lld", "%@")
def types(key): return re.findall(r"%(@|lld)", key.replace("%%", ""))
BEND = re.compile(r"\{(\d):([^{}]*)\}")

def problems(key, said, language):
    kinds = types(key); out = []
    for n, forms in BEND.findall(said):
        if int(n) > len(kinds): out.append(f"no value {n}")
        if len(forms.split("|")) != len(FORMS.get(language, ["one", "other"])): out.append(f"{len(forms.split('|'))} forms")
    plain = BEND.sub("", said); used = {int(n) for n, _ in BEND.findall(said)}
    if kinds:
        for n, kind in re.findall(r"%(\d)\$(@|lld)", plain):
            if int(n) > len(kinds) or kinds[int(n) - 1] != kind: out.append(f"%{n}${kind} does not fit")
            used.add(int(n))
        if re.search(r"%(?!\d\$(@|lld))", plain.replace("%%", "")): out.append("a bare %")
        if used != set(range(1, len(kinds) + 1)): out.append(f"values {sorted(used)} of {len(kinds)}")
    return out

def tables(language, source=None):
    """What the app reads: (Localizable.strings, Localizable.stringsdict, Said.stringsdict). SwiftUI looks into the first two by itself
    and hands a number over only for %lld; Said reads the third, for the numbers written into a text."""
    said = read(language); names = FORMS.get(language, ["one", "other"]); strings, counted, own = {}, {}, {}
    code = code_keys(every=True, source=source)
    if source: said = {k: v for k, v in said.items() if k in code}
    for key, main in ((k, v[1]) for k, v in code.items()):  # "1 file" beside "3 files", a text with nothing at a place
        if main in said and key not in said: said[key] = said[main] if types(key) == types(main) else without(key, main, said[main])
    for key, text in said.items():
        if text is None: continue
        kinds = types(key)
        strings[key] = BEND.sub(lambda m: m[2].split("|")[-1].replace("#", f"%{m[1]}${kinds[int(m[1]) - 1]}"), text)
        if BEND.search(text):
            entry = {"NSStringLocalizedFormatKey": BEND.sub(r"%\1$#@n\1@", text)}
            for n, forms in BEND.findall(text):
                forms = dict(zip(names, (f.replace("%", "%%").replace("#", "%lld") for f in forms.split("|"))))
                forms.setdefault("other", forms.get("few", forms.get("one")))
                entry["n" + n] = {"NSStringFormatSpecTypeKey": "NSStringPluralRuleType", "NSStringFormatValueTypeKey": "lld", **forms}
            (counted if "lld" in kinds else own)[key] = entry
    return strings, counted, own

def without(key, main, text):
    """The translation of a text with nothing at one of its places: "Frees 3 GB%@." without the last."""
    whole, less = re.split("%@", main), re.split("%@", key); kinds = types(main)
    for gone in range(len(kinds)):
        if whole[:gone] + [whole[gone] + whole[gone + 1]] + whole[gone + 2:] != less: continue
        if re.search(r"\{%d:" % (gone + 1), text): return None
        text = text.replace(f"%{gone + 1}$@", "")
        return re.sub(r"%(\d)\$|\{(\d):", lambda m: (f"%{int(m[1]) - (int(m[1]) > gone + 1)}$" if m[1] else "{%d:" % (int(m[2]) - (int(m[2]) > gone + 1))), text)
    return None

def missing(language):
    said = {bare(k) for k in read(language)}; path = FOLDER + "/not-shown.txt"
    none = set(map(unquote, open(path).read().splitlines())) if os.path.exists(path) else set()
    return [(k, v[0]) for k, v in code_keys().items() if v[1] is None and bare(k) not in said and k not in none]

def main():
    what = sys.argv[1] if len(sys.argv) > 1 else ""
    if what in ("list", "new"):
        for key, places in missing(sys.argv[2] if what == "new" else ""): print(quote(key)[1:-1], f"{places[0][0]}:{places[0][1]}", places[0][2], sep="\t")
    elif what == "check":
        code = {bare(k) for k in code_keys(every=True)}; bad = 0
        for language in languages():
            said = read(language)
            lines = [f"dead: {k!r}" for k in said if bare(k) not in code] + [f"{p}: {k!r}" for k, v in said.items() for p in problems(k, v, language)]
            lacks = len(missing(language)); bad += len(lines)
            print(f"{language}: {len(said)} texts, {lacks} without a translation, {len(lines)} problems", *lines[:40], sep="\n   ")
        sys.exit(1 if bad else 0)
    elif what == "build":
        for language in ["en"] + languages():  # English: a folder with nothing in it, so macOS counts it among the languages
            folder = os.path.join(sys.argv[2], language + ".lproj"); os.makedirs(folder, exist_ok=True)
            for name, table in zip(("Localizable.strings", "Localizable.stringsdict", "Said.stringsdict"), tables(language, *sys.argv[3:4])):
                if table or name == "Localizable.strings":
                    with open(os.path.join(folder, name), "wb") as f: plistlib.dump(table, f, fmt=plistlib.FMT_BINARY)
    else: sys.exit(__doc__)

if __name__ == "__main__": main()
