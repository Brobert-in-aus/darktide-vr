"""Check every game file and hooked method the Lua mod names against game source.

A game update renames files, classes and methods. The mod finds out at load,
one error at a time, and an error in the main chunk stops everything after it:
1.14 renamed action_flamer_gas.lua and VR never started. This reads the mod,
resolves each require and each hook (names built at run time included), and
looks them up in a decompiled source tree of the game version in question.

  python check-game-surface.py --game-source <tree> [--baseline <older tree>]

The tree is the caller's, for example a checkout of the public decompiled
source; nothing from it is kept here. Without a tree (no argument and no
DARKTIDE_GAME_SOURCE) the check exits 77, which CTest reports as skipped.
--baseline also lists hooked methods whose arguments or body changed since that
older tree: the name can still be there and mean something else.

A target the reader cannot resolve is a failure, not a pass: write the path out
in the source, or name the target in EXTERNAL_OBJECTS below.
"""
import argparse
import os
import re
import sys
from pathlib import Path

SKIPPED = 77
MOD_SCRIPTS = Path(__file__).resolve().parents[2] / "mods/darktidevr/scripts/mods/darktidevr"

# Engine tables: they exist only in the executable, so no source tree has them.
ENGINE_OBJECTS = {"Application", "Material", "ShadingEnvironment", "World"}
# Classes of the mod framework, not of the game.
FRAMEWORK_CLASSES = {"DMFOptionsView"}
# The mod's own functions that install a hook for their caller: the calls count.
HOOK_WRAPPERS = {"hook_action", "presentation.hook_legacy_menu"}
# Hook objects that arrive as a function argument: (module, expression) and the
# game file the caller passes.
EXTERNAL_OBJECTS = {
    ("darktidevr_eye_targets", "script_world"): "scripts/foundation/utilities/script_world",
    ("darktidevr_marker_gui", "renderer_class"): "scripts/managers/ui/ui_renderer",
    ("darktidevr_marker_metrics", "renderer_class"): "scripts/managers/ui/ui_renderer",
}
# A list one module builds and another walks: the list as its owner names it.
SHARED_LISTS = {
    ("darktidevr_ranged_evidence", "class"):
        ("darktidevr_controller_aim", "controller_aim.ranged_classes"),
}


class Unresolved(Exception):
    pass


class InsideWrapper(Exception):
    """The hook inside a HOOK_WRAPPERS function: each of its calls is checked."""


def blank_comments(text):
    """Comments become spaces, so offsets and line numbers stay true."""
    pattern = re.compile(
        r'"(?:\\.|[^"\\\n])*"|\'(?:\\.|[^\'\\\n])*\'|--\[(=*)\[.*?\]\1\]|--[^\n]*', re.S)
    return pattern.sub(
        lambda m: re.sub(r"[^\n]", " ", m[0]) if m[0].startswith("--") else m[0], text)


def split_arguments(text, start):
    """The comma-separated expressions from `start` (just inside a bracket)."""
    depth, quote, cursor, begin, parts = 0, None, start, start, []
    while cursor < len(text):
        char = text[cursor]
        if quote:
            if char == "\\":
                cursor += 1
            elif char == quote:
                quote = None
        elif char in "\"'":
            quote = char
        elif char in "([{":
            depth += 1
        elif char in ")]}":
            if depth == 0:
                parts.append((text[begin:cursor].strip(), begin))
                return [part for part in parts if part[0]], cursor
            depth -= 1
        elif char == "," and depth == 0:
            parts.append((text[begin:cursor].strip(), begin))
            begin = cursor + 1
        cursor += 1
    raise Unresolved("unbalanced brackets")


class ModFile:
    def __init__(self, path, others):
        self.name = path.stem
        self.others = others
        self.text = blank_comments(path.read_text(encoding="utf-8-sig"))

    def line(self, offset):
        return self.text.count("\n", 0, offset) + 1

    def calls(self, pattern):
        for match in re.finditer(r"(?:" + pattern + r")\s*\(", self.text):
            before = self.text[:match.start()].rstrip()
            if not before.endswith("function"):
                yield match, split_arguments(self.text, match.end())[0]

    def table_items(self, expression, offset):
        if not expression.startswith("{"):
            assigned = None
            for match in re.finditer(
                    r"(?<![\w.])" + re.escape(expression) + r"\s*=\s*(\{)", self.text[:offset]):
                assigned = match
            if not assigned:
                raise Unresolved("no table for " + expression)
            offset, expression = assigned.start(1), "{"
        else:
            offset = self.text.index(expression, max(0, offset))
        return split_arguments(self.text, offset + 1)[0]

    def loop(self, variable, offset, key=False):
        """The rows (or with key, the named fields) a loop variable walks."""
        found = None
        names = re.escape(variable) + r"\s*,\s*\w+" if key else \
            r"\w+\s*,\s*" + re.escape(variable)
        for match in re.finditer(
                r"\bfor\s+" + names + r"\s+in\s+i?pairs\s*\(", self.text[:offset]):
            found = match
        if not found:
            return None
        argument, begin = split_arguments(self.text, found.end())[0][0]
        return self.table_items(argument, begin), found.start()

    def resolve(self, expression, offset, depth=0):
        """Every value the expression takes: a list of alternatives lists.

        ("file", path) for a required game file, ("name", text) for a string.
        One inner list holds alternatives of which one is enough: the older
        name of a file the game renamed.
        """
        if depth > 8:
            raise Unresolved("too deep: " + expression)
        expression = re.sub(r"\s+or\s+false$", "", expression)
        def again(text, where):
            return self.resolve(text, where, depth + 1)
        literal = re.fullmatch(r"([\"'])([^\"']*)\1", expression)
        if literal:
            return [[("name", literal[2])]]
        joined = re.fullmatch(r"([\"'])([^\"']*)\1\s*\.\.\s*([\w.\[\]]+)", expression)
        if joined:
            return [[(kind, joined[2] + value) for kind, value in group]
                    for group in again(joined[3], offset)]
        call = re.match(r"(require|[\w.]*optional_class)\s*\(", expression)
        if call:
            begin = self.text.index(expression, max(0, offset - 1))
            values = split_arguments(self.text, begin + call.end())[0]
            groups = [again(value, where) for value, where in values]
            if call[1] == "require":
                return [[("file", item[1]) for item in group] for group in groups[0]]
            return [[("file", item[1]) for group in groups for one in group for item in one]]
        shared = SHARED_LISTS.get((self.name, expression))
        if shared:
            owner = self.others[shared[0]]
            return [group for item in owner.table_items(shared[1], len(owner.text))
                    for group in owner.resolve(*item)]
        known = EXTERNAL_OBJECTS.get((self.name, expression))
        if known:
            return [[("file", known)]]
        element = re.fullmatch(r"(\w+)\[(\d+)\]", expression)
        if element:
            loop = self.loop(element[1], offset)
            if loop:
                values = []
                for row, where in loop[0]:
                    cells = self.table_items(row, where)
                    if len(cells) >= int(element[2]):
                        values += again(*cells[int(element[2]) - 1])
                return values
            return again(*self.table_items(element[1], offset)[int(element[2]) - 1])
        # The latest of: an assignment, a loop variable, a callback argument.
        name = re.escape(expression)
        sources = []
        for match in re.finditer(r"(?<![\w.])" + name + r"\s*=\s*(?!=)", self.text[:offset]):
            sources.append((match.start(), "assigned", match.end()))
        for match in re.finditer(r"\bfunction\s*([\w.]*)\s*\(([^()]*)\)", self.text[:offset]):
            if expression in re.split(r"\s*,\s*", match[2].strip()):
                sources.append((match.start(), "argument", match))
        loop = re.fullmatch(r"\w+", expression) and self.loop(expression, offset)
        if loop:
            sources.append((loop[1], "loop", loop[0]))
        keys = re.fullmatch(r"\w+", expression) and self.loop(expression, offset, key=True)
        if keys:
            sources.append((keys[1], "keys", keys[0]))
        for _, kind, source in sorted(sources, key=lambda item: item[0], reverse=True):
            if kind == "loop":
                return [group for item in source for group in again(*item)]
            if kind == "keys":
                return [[("name", field[1])] for field in
                        (re.match(r"(\w+)\s*=", item) for item, _ in source) if field]
            if kind == "argument":
                if source[1] in HOOK_WRAPPERS:
                    raise InsideWrapper
                passed = self.passed_to(source)
                if passed:
                    return passed
            else:
                value = re.match(r"(?:" + name + r"\s+or\s+)?", self.text[source:]).end() + source
                protected = re.match(r"pcall\s*\(\s*require\s*,\s*(\"[^\"]*\")", self.text[value:])
                if protected:
                    return [[("file", protected[1].strip('"'))]]
                call = re.match(r"(?:require|[\w.]*optional_class)\s*\(", self.text[value:])
                if call:
                    _, end = split_arguments(self.text, value + call.end())
                    return again(self.text[value:end + 1], value)
        raise Unresolved(expression)

    def passed_to(self, function):
        """The hook_require path whose callback this function is."""
        paths = []
        for match, arguments in self.calls(r":hook_require"):
            callback, begin = arguments[1]
            begin = self.text.index(callback, begin)
            if begin == function.start() or function[1] and callback == function[1]:
                paths += [[("file", item[1]) for item in group]
                          for group in self.resolve(*arguments[0])]
        return paths


class Game:
    """One decompiled source tree: files, classes and their methods."""

    def __init__(self, root):
        self.root = Path(root)
        if not (self.root / "scripts").is_dir():
            raise SystemExit(f"{root} has no scripts folder: not a game source tree")
        self.classes = {}
        self.files = {}
        for folder, _, names in os.walk(self.root / "scripts"):
            for name in names:
                if name.endswith(".lua"):
                    path = Path(folder) / name
                    text = path.read_text(encoding="utf-8", errors="replace")
                    key = path.relative_to(self.root).as_posix()[:-4]
                    self.files[key] = text
                    for match in re.finditer(
                            r"\bclass\(\"(\w+)\"(?:,\s*\"(\w+)\")?", text):
                        self.classes.setdefault(match[1], (key, match[2]))

    def method(self, key, method, class_name=None):
        """(file, arguments, body) of a method, looked up through base classes."""
        for _ in range(12):
            text = self.files.get(key)
            if text is None:
                return None
            if class_name is None:
                returned = re.findall(r"^return (\w+)\s*$", text, re.M)
                declared = returned and re.search(
                    r"\b" + returned[-1] + r"\s*=\s*class\(\"(\w+)\"", text)
                class_name = declared[1] if declared else None
                variable = returned[-1] if returned else r"\w+"
            else:
                declared = re.search(r"(\w+)\s*=\s*class\(\"" + class_name + r"\"", text)
                variable = declared[1] if declared else r"\w+"
            found = re.search(
                r"^(?:" + variable + r"\." + method + r"\s*=\s*function\s*\(([^)]*)\)"
                r"|function " + variable + r"[.:]" + method + r"\s*\(([^)]*)\))(.*?)^end",
                text, re.M | re.S)
            if found:
                arguments = found[1] if found[1] is not None else found[2]
                return key, re.sub(r"\s+", " ", arguments.strip()), found[3]
            base = class_name and self.classes.get(class_name, (None, None))[1]
            if not base or base not in self.classes:
                return None
            key, class_name = self.classes[base][0], base
        return None


def collect(mod_files):
    """(required files, hooks, unresolved) named by the mod."""
    requires, hooks, unresolved = [], [], []
    for mod in mod_files:
        for match, arguments in mod.calls(r"(?<![\w.])require|:hook_require|[\w.]*optional_class"):
            where = f"{mod.name}:{mod.line(match.start())}"
            optional = "optional_class" in match[0]
            try:
                groups = [mod.resolve(*argument)
                          for argument in (arguments if optional else arguments[:1])]
                if optional:
                    groups = [[[item for group in groups for one in group for item in one]]]
                for group in groups[0]:
                    requires.append((where, [item[1] for item in group]))
            except Unresolved as problem:
                unresolved.append((where, "require " + str(problem)))
        for match in re.finditer(r"\bpcall\s*\(\s*require\s*,\s*\"([^\"]*)\"", mod.text):
            requires.append((f"{mod.name}:{mod.line(match.start())}", [match[1]]))
        wrappers = "|".join(r"(?<![\w.])" + re.escape(name) for name in HOOK_WRAPPERS)
        for match, arguments in mod.calls(r"\bmod:hook(?:_safe|_origin)?|" + wrappers):
            where = f"{mod.name}:{mod.line(match.start())}"
            if arguments[0][0] in ENGINE_OBJECTS:
                continue
            row = re.fullmatch(r"(\w+)\[1\]", arguments[0][0])
            try:
                if row and arguments[1][0] == row[1] + "[2]":
                    # A row of a table holds the object and its method together.
                    pairs = []
                    for item, begin in mod.loop(row[1], match.start())[0]:
                        cells = mod.table_items(item, begin)
                        pairs.append((mod.resolve(*cells[0]), mod.resolve(*cells[1])))
                elif re.fullmatch(r"\w+\[2\]", arguments[1][0]):
                    variable = arguments[1][0][:-3]
                    pairs = []
                    for item, begin in mod.loop(variable, match.start())[0]:
                        cells = mod.table_items(item, begin)
                        target = re.sub(r"\b" + variable + r"\[1\]\s*\)?$", "", arguments[0][0])
                        prefix = re.search(r"[\"']([^\"']*)[\"']\s*\.\.", target)
                        first = mod.resolve(*cells[0])
                        if prefix:
                            first = [[("file", prefix[1] + one[1]) for one in group]
                                     for group in first]
                        pairs.append((first, mod.resolve(*cells[1])))
                else:
                    pairs = [(mod.resolve(*arguments[0]), mod.resolve(*arguments[1]))]
            except InsideWrapper:
                continue
            except Unresolved as problem:
                unresolved.append((where, "hook " + str(problem)))
                continue
            if not any(objects and methods for objects, methods in pairs):
                unresolved.append((where, "hook: no target at all for " + arguments[0][0]))
            # `if class[method] then mod:hook(class, method, ...)`: a method the
            # mod looks for first may be gone, but not every one of them.
            guard = r"\bif\s+" + re.escape(f"{arguments[0][0]}[{arguments[1][0]}]") + r"\s+then\s*$"
            guarded = re.search(guard, mod.text[:match.start()])
            for objects, methods in pairs:
                for target in objects:
                    if guarded:
                        hooks.append((where, target, [method[0][1] for method in methods], True))
                        continue
                    for method in methods:
                        hooks.append((where, target, [method[0][1]], False))
    return requires, hooks, unresolved


def locate(game, target, method):
    """The method found through the first alternative this tree has, or why not."""
    missing = []
    for kind, value in target:
        if kind == "file":
            if value in game.files:
                return game.method(value, method), value
            missing.append("no file " + value)
        elif value in game.classes:
            return game.method(game.classes[value][0], method, value), value
        else:
            missing.append("no class " + value)
    return None, "; ".join(missing)


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--game-source", default=os.environ.get("DARKTIDE_GAME_SOURCE"))
    parser.add_argument("--baseline", help="older tree: list hooked methods that changed")
    parser.add_argument("--mod-scripts", type=Path, default=MOD_SCRIPTS)
    parser.add_argument("--list", action="store_true", help="print every resolved target")
    options = parser.parse_args()
    if not options.game_source:
        print("game_surface=skipped: pass --game-source or set DARKTIDE_GAME_SOURCE")
        return SKIPPED
    by_name = {}
    for path in sorted(options.mod_scripts.glob("*.lua")):
        by_name[path.stem] = ModFile(path, by_name)
    mod_files = list(by_name.values())
    requires, hooks, unresolved = collect(mod_files)
    game = Game(options.game_source)
    baseline = Game(options.baseline) if options.baseline else None
    problems = [f"{where}: cannot resolve {what}" for where, what in unresolved]
    checked = 0
    for where, paths in requires:
        paths = [path for path in paths if path.startswith("scripts/")]
        if not paths:
            continue
        checked += 1
        if options.list:
            print("require", where, " | ".join(paths))
        if not any(path in game.files for path in paths):
            problems.append(f"{where}: no game file {' or '.join(paths)}")
    changed = {}
    for where, target, methods, guarded in hooks:
        if all(value in FRAMEWORK_CLASSES for _, value in target):
            continue
        located = [(method, *locate(game, target, method)) for method in methods]
        if options.list:
            for method, found, name in located:
                print("hook", where, name, method, found and found[0])
        if not all(found for _, found, _ in located) and not (
                guarded and any(found for _, found, _ in located)):
            name = located[0][2]
            problems.append(f"{where}: hook {' or '.join(methods)}: "
                            + (name if name.startswith("no ") else f"no method in {name}"))
        for method, found, _ in located if baseline else ():
            before, _ = locate(baseline, target, method)
            if found and (not before or before[1:] != found[1:]):
                kind = "arguments" if before and before[1] != found[1] else \
                    "body" if before else "new"
                changed[(found[0], method)] = (kind, where, before and before[1], found[1])
    for (key, method), (kind, where, before, after) in sorted(changed.items()):
        print(f"changed {kind} {key} {method} ({where})"
              + (f"\n    was ({before})\n    now ({after})" if kind == "arguments" else ""))
    for problem in problems:
        print("FAIL " + problem)
    print(f"game_surface={'fail' if problems else 'pass'} requires={checked} hooks={len(hooks)} "
          f"problems={len(problems)}")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
