#!/usr/bin/env python3
"""Compares the test names of every language with tests.json (or lists them with --dump)."""
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LANGS = ["java", "kotlin", "typescript", "python", "go", "dart"]


def camel(suite):
    return "".join(p.capitalize() for p in suite.split("-"))


def snake(suite):
    return suite.replace("-", "_")


def files(lang, suite):
    c, s = camel(suite), snake(suite)
    return {
        "java": ROOT / f"java/src/test/java/dev/graphlink/data/{c}Test.java",
        "kotlin": ROOT / f"kotlin/src/test/kotlin/dev/graphlink/data/{c}Test.kt",
        "typescript": ROOT / f"typescript/test/{suite}.test.ts",
        "python": ROOT / f"python/tests/test_{s}.py",
        "go": ROOT / f"go/tests/{s}_test.go",
        "dart": ROOT / f"dart/test/{s}_test.dart",
    }[lang]


def key(text):
    return re.sub(r"[^a-z0-9]", "", text.lower())


def names(lang, suite):
    path = files(lang, suite)
    if not path.exists():
        return None
    src = path.read_text()
    if lang == "java":
        return re.findall(r"@Test[^\n]*\n(?:\s*@\w+[^\n]*\n)*\s*(?:public\s+)?(?:void|Stream<DynamicTest>)\s+(\w+)\s*\(", src)
    if lang == "kotlin":
        return re.findall(r"@Test[^\n]*\n(?:\s*@\w+[^\n]*\n)*\s*fun\s+(\w+)\s*\(", src)
    if lang == "typescript":
        return [a or b for a, b in re.findall(r"^\s*(?:it|test)\(\s*(?:'([^']*)'|\"([^\"]*)\")", src, re.M)]
    if lang == "dart":
        return [a or b for a, b in re.findall(r"^\s*test\(\s*(?:'([^']*)'|\"([^\"]*)\")", src, re.M)]
    if lang == "python":
        return re.findall(r"^\s*(?:async\s+)?def\s+(test_\w+)\s*\(", src, re.M)
    if lang == "go":
        prefix = "Test" + camel(suite)
        found = re.findall(r"^func\s+(Test\w+)\s*\(", src, re.M)
        return found, prefix
    raise ValueError(lang)


def comparable(lang, suite):
    got = names(lang, suite)
    if got is None:
        return None
    if lang == "go":
        found, prefix = got
        return [key(n[len(prefix):]) if n.startswith(prefix) else "!" + key(n) for n in found]
    if lang == "python":
        return [key(n[len("test_"):]) for n in got]
    return [key(n) for n in got]


def ident(lang, suite, sentence):
    words = re.findall(r"[A-Za-z0-9]+", sentence)
    if lang in ("java", "kotlin"):
        return words[0][0].lower() + words[0][1:] + "".join(w[0].upper() + w[1:] for w in words[1:])
    if lang == "python":
        return "test_" + "_".join(w.lower() for w in words)
    if lang == "go":
        return "Test" + camel(suite) + "".join(w[0].upper() + w[1:] for w in words)
    return sentence


def rename(lang, suite, old, new_sentence):
    path = files(lang, suite)
    src = path.read_text()
    if lang in ("typescript", "dart"):
        for q in ("'", '"'):
            if f"({q}{old}{q}" in src:
                src = src.replace(f"({q}{old}{q}", "(" + q + new_sentence.replace(q, "") + q, 1)
                break
    else:
        src = re.sub(r"\b" + re.escape(old) + r"\b", ident(lang, suite, new_sentence), src)
    path.write_text(src)


def fix(apply):
    import difflib
    spec = json.loads((ROOT / "tests.json").read_text())
    for suite, expected in spec.items():
        want = {key(t): t for t in expected}
        for lang in LANGS:
            raw = names(lang, suite)
            if raw is None:
                continue
            if lang == "go":
                raw = raw[0]
            comp = comparable(lang, suite)
            pairs = list(zip(raw, comp))
            free_want = [k for k in want if k not in comp]
            for old, k in pairs:
                if k in want or not free_want:
                    continue
                best = max(free_want, key=lambda w: difflib.SequenceMatcher(None, k, w).ratio())
                score = difflib.SequenceMatcher(None, k, best).ratio()
                if score < 0.55:
                    continue
                print(f"{suite}/{lang}: {old} -> {want[best]} ({score:.2f})")
                if apply:
                    rename(lang, suite, old, want[best])
                free_want.remove(best)


def main():
    if "--fix" in sys.argv or "--fix-dry" in sys.argv:
        fix("--fix" in sys.argv)
        return 0
    spec = json.loads((ROOT / "tests.json").read_text()) if (ROOT / "tests.json").exists() else {}
    if "--dump" in sys.argv:
        suite = sys.argv[sys.argv.index("--dump") + 1]
        for lang in LANGS:
            print(f"== {lang}")
            got = names(lang, suite)
            if got is None:
                print("  (missing file)")
                continue
            for n in got[0] if lang == "go" else got:
                print("  " + n)
        return 0
    bad = 0
    for suite, expected in spec.items():
        want = [key(t) for t in expected]
        for lang in LANGS:
            got = comparable(lang, suite)
            if got is None:
                print(f"{suite}/{lang}: file missing")
                bad += 1
                continue
            missing = [t for t, k in zip(expected, want) if k not in got]
            extra = [g for g in got if g not in want]
            order = [g for g in got if g in want]
            wanted_order = [k for k in want if k in got]
            if missing or extra or order != wanted_order:
                bad += 1
                print(f"{suite}/{lang}:")
                for m in missing:
                    print(f"  missing: {m}")
                for e in extra:
                    print(f"  extra: {e}")
                if not missing and not extra:
                    print("  out of order")
    if not bad:
        print("parity ok")
    return 1 if bad else 0


sys.exit(main())
