"""The game-source check against a made-up mod and two made-up game versions."""
import os
import subprocess
import sys
import tempfile
from pathlib import Path

checker = sys.argv[1]
ACTIONS = "scripts/weapon/actions/"

MOD = '''
-- require("scripts/only/in_a_comment")
local function hook_action(class, method, callback)
    if class then mod:hook(class, method, callback) end
end
local flame = {
    optional_class("scripts/weapon/actions/action_shoot_flame",
        "scripts/weapon/actions/action_flame"),
}
controller_aim.ranged_classes = {
    optional_class("scripts/weapon/actions/action_shoot_beam"),
    flame[1],
}
for _, class in pairs(controller_aim.ranged_classes) do
    mod:hook(class, "_prepare", prepare)
end
for _, class in pairs(flame) do
    for _, method in ipairs({"_acquire", "_gone_long_ago"}) do
        if class[method] then
            mod:hook(class, method, acquire)
        end
    end
end
for _, entry in ipairs({{"action_sweep", "start"}, {"action_push", "_push"}}) do
    mod:hook(require("scripts/weapon/actions/" .. entry[1]), entry[2], melee)
end
hook_action(require("scripts/weapon/actions/action_push"), "_push", melee)
mod:hook_require("scripts/hud/view", function(class)
    mod:hook_safe(class, "draw", draw)
end)
mod:hook("HudView", "draw", draw)
mod:hook(World, "update_scene", nothing)
'''


def game_class(name, base=None, **methods):
    lines = [f'local {name} = class("{name}"' + (f', "{base}")' if base else ")")]
    for method, arguments in methods.items():
        lines += [f"{name}.{method} = function ({arguments})", "\treturn true", "end"]
    return "\n".join(lines + ["return " + name, ""])


OLD = {
    ACTIONS + "action_shoot": game_class("ActionShoot", _prepare="self, t"),
    ACTIONS + "action_shoot_beam": game_class("ActionShootBeam", "ActionShoot", _shoot="self"),
    ACTIONS + "action_flame": game_class("ActionFlame", "ActionShoot", _acquire="self, t"),
    ACTIONS + "action_sweep": game_class("ActionSweep", start="self"),
    ACTIONS + "action_push": game_class("ActionPush", _push="self"),
    "scripts/hud/view": game_class("HudView", draw="self, dt"),
}
RENAMED = dict(OLD)
del RENAMED[ACTIONS + "action_flame"]
RENAMED[ACTIONS + "action_shoot_flame"] = game_class(
    "ActionShootFlame", "ActionShoot", _acquire="self, dt, t")


def write(root, files):
    for name, text in files.items():
        path = Path(root) / (name + ".lua")
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
    return str(root)


with tempfile.TemporaryDirectory() as folder:
    folder = Path(folder)
    environment = {key: value for key, value in os.environ.items()
                   if key != "DARKTIDE_GAME_SOURCE"}

    def check(mod, game=None, *more):
        scripts = folder / "mod"
        write(scripts, {"darktidevr_fixture": mod})
        command = [sys.executable, "-B", checker, "--mod-scripts", str(scripts), *more]
        if game is not None:
            tree = tempfile.mkdtemp(dir=folder)
            command += ["--game-source", write(tree, game)]
        done = subprocess.run(command, capture_output=True, text=True, env=environment)
        return done.returncode, done.stdout + done.stderr

    def without(tree, name):
        return {key: text for key, text in tree.items() if key != name}

    code, text = check(MOD)
    assert code == 77 and "skipped" in text, text
    for tree in (OLD, RENAMED):
        code, text = check(MOD, tree)
        assert code == 0 and "requires=6 hooks=8 problems=0" in text, text

    # A renamed file the mod does not know, a method gone, a base class gone.
    code, text = check(MOD, without(OLD, ACTIONS + "action_flame"))
    assert code == 1 and "action_shoot_flame or " in text and "action_flame" in text, text
    code, text = check(MOD, without(OLD, ACTIONS + "action_sweep"))
    assert code == 1 and "no game file " + ACTIONS + "action_sweep" in text, text
    code, text = check(MOD, OLD | {"scripts/hud/view": game_class("HudView", paint="self")})
    assert code == 1 and text.count("hook draw: no method in") == 2, text
    code, text = check(MOD, without(OLD, ACTIONS + "action_shoot"))
    assert code == 1 and "hook _prepare: no method in" in text, text
    # One of the guarded methods may be missing, not both.
    code, text = check(MOD, OLD | {
        ACTIONS + "action_flame": game_class("ActionFlame", "ActionShoot", _shoot="self")})
    assert code == 1 and "hook _acquire or _gone_long_ago" in text, text

    # What the reader cannot follow is a failure, not silence.
    code, text = check(MOD + 'mod:hook(somewhere.else_entirely, "draw", draw)\n', OLD)
    assert code == 1 and "cannot resolve hook somewhere.else_entirely" in text, text
    code, text = check(MOD + 'local built = {}\nfor _, class in ipairs(built) do\n'
                             '    mod:hook(class, "draw", draw)\nend\n', OLD)
    assert code == 1 and "no target at all" in text, text

    # The same name with other arguments is reported against an older tree.
    older = write(folder / "older", OLD | {
        "scripts/hud/view": game_class("HudView", draw="self, t, dt")})
    code, text = check(MOD, OLD, "--baseline", older)
    assert code == 0 and "changed arguments scripts/hud/view draw" in text, text
    assert "was (self, t, dt)" in text and "now (self, dt)" in text, text

print("game_surface_reader=pass")
