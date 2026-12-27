-- Exercise the copied-class dispatch used by Stingray, not a base-only hook.
-- Game 1.14 renamed the flame files and the shot component; "1.13" as the
-- second argument runs everything against the older names.
local older = arg[2] == "1.13"
local component_name = older and "_action_component" or "_action_shoot_component"
local flamer = older and "action_flamer_gas" or "action_shoot_flamer_gas"
local other_flamer = older and "action_shoot_flamer_gas" or "action_flamer_gas"
local modules, paths = {}, {
    "action_shoot_hit_scan", "action_shoot_pellets", "action_shoot_projectile",
    flamer, flamer .. "_burst",
}
local action_root = "scripts/extension_systems/weapon/actions/"
local function stock_prepare(self, marker)
    assert(marker == 42)
    local a = self[component_name]
    local first = self._multi_fire_mode ~= 2 or
        (a.num_shots_fired + 1) % #self._base_fire_configurations == 1
    if first then
        -- Stand-ins for the stock local recoil/sway/spread applied to the
        -- supplied pose, once per simultaneous group.
        a.shooting_rotation = self._first_person_component.rotation + 7
        a.shooting_position = self._first_person_component.position
        a.authors = (a.authors or 0) + 1
    end
    self.fx_rotation = self._first_person_component.rotation
    a.num_shots_fired = a.num_shots_fired + 1
    return "prepared", nil, marker
end
local base = {_prepare_shooting = stock_prepare}
modules[action_root .. "action_shoot"] = base
local function stock_throw(self, marker)
    assert(marker==42)
    self.launches=(self.launches or 0)+1
    return self._first_person_component.position,nil,self._first_person_component.rotation,65
end
modules[action_root.."action_spawn_projectile"]={
    _spawn_projectile_unit=stock_throw,_fire_projectile=stock_throw}
modules[action_root.."action_weapon_throw"]={
    _spawn_projectile_unit=stock_throw,_fire_projectile=stock_throw}
local lightning_routes={
    {action_root..'modules/chain_lightning_targeting_action_module','fixed_update'},
    {action_root..'modules/psyker_chain_lightning_single_targeting_action_module','fixed_update'},
    {action_root..'action_chain_lightning','_deal_damage'},
}
for _,route in ipairs(lightning_routes) do modules[route[1]]={[route[2]]=stock_throw} end
for _, name in ipairs(paths) do
    modules[action_root .. name] = {
        __class_name = name, _prepare_shooting = base._prepare_shooting,
        _acquire_targets = function(self) return self._first_person_component.rotation end,
        _acquire_suppressed_units = function(self) return self._first_person_component.rotation end,
    }
end
modules[action_root .. "action_shoot_pellets"]._prepare_shooting = function(self, ...)
    base._prepare_shooting(self, ...)
    self.pellets_fired = 0
end
local absent = {[action_root .. other_flamer] = true, [action_root .. other_flamer .. "_burst"] = true}
require = function(path)
    if absent[path] then error("module '" .. path .. "' not found:\n\tno field package.preload") end
    if path:find("multi_fire_modes", 1, true) then return {simultaneous = 2} end
    modules[path] = modules[path] or {}
    return modules[path]
end
local player, remote = {}, {}
local private, enabled = true, true
Managers = {
    player = {local_player = function() return {player_unit = player} end},
    state = {game_mode = {game_mode_name = function()
        return private and "shooting_range" or "mission"
    end}},
}
local safe_hooks,commands,echoes,errors={},{},{},{}
local mod = {
    hook = function(_, class, method, callback)
        local original = class[method] or function() end
        class[method] = function(...) return callback(original, ...) end
    end,
    hook_safe = function(_,class,method,callback)
        safe_hooks[class]=safe_hooks[class] or {}; safe_hooks[class][method]=callback
    end, command = function(_,name,_,callback) commands[name]=callback end, info = function() end,
    echo=function(_,format,...) echoes[#echoes+1]=string.format(format,...) end,
    error=function(_,format,...) errors[#errors+1]=string.format(format,...) end,
}
local aim = assert(loadfile(arg[1]))()
-- The mod resolves a role to a physical side in one place
-- (presentation.hand_side, docs/phase1/handedness-audit-2026-09-16.md); with
-- no role policy set it answers right-dominant, as the mod does.
local aim_presentation = {controller_aim_target = function()
    if enabled then return 20, 100 end
end}
aim_presentation.hand_side = function(role)
    local roles = aim_presentation.weapon_hand_roles
    if roles then return roles.physical(role) end
    return role == 'support' and 'left' or 'right'
end
aim.install(mod, aim_presentation, {authoring_enabled = true, last_sequence = 1})
assert(#errors == 0, "reported a class this version has: " .. tostring(errors[1]))
local actual_muzzle = aim.third_person_muzzle
aim.third_person_muzzle = function() return nil end
local shared = {position = 1, rotation = 10, other = "unchanged"}
local function action(class, group)
    return setmetatable({_player_unit = player, _first_person_component = shared,
        [component_name] = {num_shots_fired = 0}, _multi_fire_mode = group and 2 or 1,
        _base_fire_configurations = group and {{}, {}} or {{}},
    }, {__index = class})
end
assert(base._prepare_shooting == stock_prepare, "base mutation cannot cover copied classes")
for _, name in ipairs(paths) do
    local class = modules[action_root .. name]
    assert(class._prepare_shooting ~= stock_prepare, "concrete route missed: " .. name)
    for _, group in ipairs({false, true}) do
        local a = action(class, group)
        for shot = 1, 4 do
            local x, y, z = a:_prepare_shooting(42)
            if name == "action_shoot_pellets" then
                assert(x == nil and y == nil and z == nil and a.pellets_fired == 0)
            else
                assert(x == "prepared" and y == nil and z == 42)
            end
            assert(a[component_name].shooting_rotation == 107, "head aim or double transform")
            assert(a[component_name].shooting_position == 20, "head origin fallback")
            assert(a.fx_rotation == 100, "muzzle FX used head rotation")
            assert(a._first_person_component == shared, "scoped pose leaked")
        end
        assert(a[component_name].authors == (group and 2 or 4), "changed group authoring")
        if name:find("flamer", 1, true) then
            assert(a:_acquire_targets() == 100 and a:_acquire_suppressed_units() == 100)
            assert(a._first_person_component == shared)
        end
    end
end
local a = action(modules[action_root .. paths[1]])
for _, case in ipairs({"remote", "untracked", "not_private"}) do
    a._player_unit = case == "remote" and remote or player
    enabled, private = case ~= "untracked", case ~= "not_private"
    a:_prepare_shooting(42)
    assert(a[component_name].shooting_rotation == 17, "changed unsupported owner/state")
end
a._player_unit, enabled, private = player, true, true
assert(not pcall(aim.with_ranged_pose, a, function(self)
    assert(self._first_person_component.rotation == 100)
    error("fixture")
end))
assert(a._first_person_component == shared and shared.rotation == 10)
aim.third_person_muzzle = function() return 50 end
aim.converged_rotation = function(origin, position, rotation)
    assert(origin == 50 and position == 20 and rotation == 100)
    return 120
end
a:_prepare_shooting(42)
assert(a[component_name].shooting_position == 50)
assert(a[component_name].shooting_rotation == 127, "lost stock offset at converged muzzle")
assert(a._first_person_component == shared)
-- Barrel lookup runs before stock increments the counter.
local source_seen
Unit = {alive = function() return true end, world_position = function(_, node) return node end,
    world_rotation=function(_,node) return node+100 end}
a._action_settings = {fx = {alternate_muzzle_flashes = true}}
a._muzzle_fx_source_name, a._muzzle_fx_source_secondary_name = "left", "right"
a[component_name].current_fire_config = 1
a._fire_configurations = function() return {{}} end
a._reference_attachment_id = function() return nil end
a._fx_extension = {vfx_spawner_unit_and_node = function(_, source)
    source_seen = source
    return {}, 50, {}, 60
end}
for shot = 0, 3 do
    a[component_name].num_shots_fired = shot
    assert(actual_muzzle(a) == 60)
    assert(source_seen == (shot % 2 == 0 and "left" or "right"))
    a[component_name].num_shots_fired=shot+1
    local position,rotation=actual_muzzle(a,shot)
    assert(position==60 and rotation==160)
    assert(source_seen == (shot % 2 == 0 and "left" or "right"),'post-dispatch evidence selected the next barrel')
end
local throw=action(modules[action_root.."action_weapon_throw"])
throw._action_settings={kind='weapon_throw'}
throw._weapon_template={keywords={'melee','dual_shivs','p1'}}
for _,method in ipairs({'_spawn_projectile_unit','_fire_projectile'}) do
    assert(modules[action_root.."action_weapon_throw"][method]~=stock_throw)
    local p,n,r,s=throw[method](throw,42)
    assert(p==20 and n==nil and r==100 and s==65)
    assert(throw._first_person_component==shared)
end
assert(throw.launches==2,'duplicated stock launch')
local p,_,r=modules[action_root.."action_spawn_projectile"]._fire_projectile(throw,42)
assert(p==1 and r==10,'changed the staff-only base policy')
for _,case in ipairs({'remote','untracked','not_private','node','homing','position','other_weapon','other_action'}) do
    throw._player_unit=case=='remote' and remote or player
    enabled,private=case~='untracked',case~='not_private'
    throw._weapon_template.keywords=case=='other_weapon' and {'melee'} or {'dual_shivs'}
    throw._action_settings={kind=case=='other_action' and 'spawn_projectile' or 'weapon_throw',
        spawn_node=case=='node' and 'hand' or nil,
        track_towards_target=case=='homing',track_towards_position=case=='position'}
    local p,_,r=throw:_fire_projectile(42)
    assert(p==1 and r==10,'changed unsupported throw: '..case)
    assert(throw._first_person_component==shared)
end
enabled,private=true,true
throw._action_settings={kind='weapon_throw'}
assert(not pcall(aim.with_weapon_throw_pose,throw,function(self)
    assert(self._first_person_component.rotation==100)
    error('throw failure')
end))
assert(throw._first_person_component==shared and shared.rotation==10)
-- Ability knives share ActionSpawnProjectile, with an explicit template policy.
local knife=action(modules[action_root.."action_spawn_projectile"])
for _,name in ipairs({'zealot_throwing_knives','psyker_throwing_knives'}) do
    knife._weapon_template={name=name,keywords={name=='psyker_throwing_knives' and 'psyker' or 'zealot'}}
    knife._action_settings={kind='spawn_projectile',track_towards_target=name=='psyker_throwing_knives',
        target_finder_module_class_name='smart_target_targeting'}
    for _,method in ipairs({'_spawn_projectile_unit','_fire_projectile'}) do
        local p,n,r,s=knife[method](knife,42)
        assert(p==20 and n==nil and r==100 and s==65)
        assert(knife._first_person_component==shared)
    end
end
assert(knife.launches==4)
for _,case in ipairs({'remote','untracked','not_private','node','position','other_template','other_module','other_action'}) do
    knife._player_unit=case=='remote' and remote or player
    enabled,private=case~='untracked',case~='not_private'
    knife._weapon_template={name=case=='other_template' and 'psyker_other' or 'psyker_throwing_knives',keywords={'psyker'}}
    knife._action_settings={kind=case=='other_action' and 'weapon_throw' or 'spawn_projectile',
        spawn_node=case=='node' and 'hand' or nil,track_towards_position=case=='position',
        track_towards_target=true,target_finder_module_class_name=case=='other_module' and 'other' or 'smart_target_targeting'}
    local p,_,r=knife:_fire_projectile(42)
    assert(p==1 and r==10,'changed unsupported knife: '..case)
    assert(knife._first_person_component==shared)
end
print("ranged_aim=pass copied_classes=6 simultaneous_groups=pass throwing_guards=pass knife_routes=pass scope_recovery=pass")
-- Exercise the shared mission authority decision through real preparation
-- hooks. Remote units and remote-server sessions must retain stock poses.
local context=dofile(arg[1]:gsub("darktidevr_controller_aim.lua$", "darktidevr_gameplay_context.lua"))
local mode,owns="coop_complete_objective",true
local session={is_server=function() return owns end}
aim.presentation.is_controller_aim_mode=function() return context.aim_mode(mode,session) end
aim.third_person_muzzle=function() return nil end
enabled=true
for _,owner in ipairs({player,remote}) do
    for _,authority in ipairs({true,false}) do
        owns=authority
        local mission_action=action(modules[action_root..paths[1]])
        mission_action._player_unit=owner
        mission_action:_prepare_shooting(42)
        local permitted=owner==player and authority
        assert(mission_action[component_name].shooting_rotation==(permitted and 107 or 17))
        assert(mission_action[component_name].shooting_position==(permitted and 20 or 1))
        assert(mission_action._first_person_component==shared)
    end
end
owns=true
local mission_action=action(modules[action_root..paths[1]])
mission_action:_prepare_shooting(42)
owns=false
mission_action:_prepare_shooting(42)
assert(mission_action[component_name].shooting_rotation==17,"host loss retained hand authoring")
print("mission_ranged=pass local_authority local_player stock_remote host_loss scope_restore")
local network_hook=safe_hooks[modules["scripts/extension_systems/aim/player_unit_aim_extension"]].fixed_update
Quaternion={forward=function(rotation) return rotation end}
local writes=0
GameSession={set_game_object_field=function(session_id,object_id,field,value)
    assert(session_id==3 and object_id==4 and field=="aim_direction" and value==100)
    writes=writes+1
end}
local extension={_is_server=true,_game_session_id=3,_game_object_id=4}
owns=true
network_hook(extension,player)
assert(writes==1)
network_hook(extension,remote)
extension._is_server=false
network_hook(extension,player)
extension._is_server=true
owns=false
network_hook(extension,player)
assert(writes==1,"remote unit/client/host-loss authored server aim")
print("mission_aim_replication=pass local_server_only")
-- The proving range deliberately declines every local hand-pose override.
-- Prepared attacks use the simulation component already authored from input.
aim.presentation.is_controller_aim_mode=function() return false end
aim.presentation.online_rules={enabled=function() return true end}
for _,name in ipairs(paths) do
    local stock_action=action(modules[action_root..name])
    stock_action:_prepare_shooting(42)
    assert(stock_action[component_name].shooting_position==shared.position)
    assert(stock_action[component_name].shooting_rotation==shared.rotation+7)
    assert(stock_action._first_person_component==shared)
end
local reticles=0
aim.publish_reticle=function(ext,position,rotation)
    assert(position==shared.position and rotation==shared.rotation)
    assert(ext._first_person_component==shared); reticles=reticles+1
end
local smart=modules['scripts/extension_systems/smart_targeting/player_unit_smart_targeting_extension']
smart.fixed_update({_unit=player,_is_local_unit=true,_first_person_component=shared})
assert(reticles==1,'Online reticle did not use the stock simulated origin')
smart.fixed_update({_unit=remote,_is_local_unit=false,_first_person_component=shared})
assert(reticles==1,'Changed remote reticle')
local stock_publisher=aim.publish_reticle
aim.presentation.online_reticle={pose=function(ext,t)
    assert(t==456,'reticle lost fixed-frame time')
    return ext._first_person_component.position,ext._first_person_component.rotation+7
end}
aim.publish_reticle=function(ext,position,rotation)
    assert(position==shared.position and rotation==shared.rotation+7,'gun centre preview was ignored')
    assert(ext._first_person_component==shared)
end
smart.fixed_update({_unit=player,_is_local_unit=true,_first_person_component=shared},player,1/60,456,42)
aim.presentation.online_reticle=nil; aim.publish_reticle=stock_publisher
local native_clears=0
aim.presentation.publish_gameplay_aim_state=function(active,hit,distance)
    assert(not active and not hit and distance==0); native_clears=native_clears+1
end
for _,online in ipairs({true,false}) do
    aim.reticle_world_point={}; aim.reticle_hit_unit={}; aim.reticle_point_owner={}
    aim.presentation.online_rules.enabled=function() return online end
    -- Missing simulation component online, or unavailable hand aim in the
    -- local pose mode, must invalidate convergence and HUD target caches.
    smart.fixed_update({_unit=player,_is_local_unit=true})
    assert(aim.reticle_world_point==nil and aim.reticle_hit_unit==nil and aim.reticle_point_owner==nil)
end
assert(native_clears==2)
aim.presentation.online_rules.enabled=function() return true end
for _,route in ipairs(lightning_routes) do
    for _,unit in ipairs({player,remote}) do
        local target_action=action(modules[route[1]])
        target_action._player_unit=unit
        local position,empty,rotation,marker=target_action[route[2]](target_action,42)
        assert(position==shared.position and rotation==shared.rotation and empty==nil and marker==65)
        assert(target_action._first_person_component==shared)
    end
end
print('online_range_ranged=pass stock_origins stock_preparation simulated_reticle remote_unchanged')
-- Exercise role routing through concrete attack hooks without swapping raw
-- physical readers or the local player's anatomical skeleton.
local Roles=dofile(arg[1]:gsub('darktidevr_controller_aim.lua$', 'darktidevr_weapon_hand_roles.lua'))
aim.presentation.is_controller_aim_mode=function() return true end
aim.presentation.weapon_hand_roles=Roles.new('left')
local left_available=true
aim.presentation.left_controller_aim_target=function()
    if left_available then return 30,200 end
end
assert(aim.target('dominant')==30 and aim.target('support')==20)
assert(aim.target('right')==20 and aim.target('left')==30 and aim.target('unknown')==nil)
for _,name in ipairs(paths) do
    local left_action=action(modules[action_root..name])
    left_action:_prepare_shooting(42)
    assert(left_action[component_name].shooting_position==30 and
        left_action[component_name].shooting_rotation==207)
    assert(left_action._first_person_component==shared)
end
left_available=false
assert(aim.target('dominant')==nil and aim.target('support')==20)
local lost=action(modules[action_root..paths[1]])
lost:_prepare_shooting(42)
assert(lost[component_name].shooting_position==shared.position and
    lost[component_name].shooting_rotation==shared.rotation+7,'Tracking loss fell back to the other hand')
print('weapon_roles_ranged=pass dominant_input physical_identity tracking_loss stock_fallback')
-- The shared runtime helper and the standalone range fallback must reject a
-- retiring mode owner before a shot or status command escapes its scope.
aim.presentation.is_controller_aim_mode=nil
aim.presentation.online_rules=nil
for _,owner in ipairs({{},17,true,
        setmetatable({}, {__index=function() error('retired mode lookup') end}),
        {game_mode_name=function() error('retired mode call') end},
        {game_mode_name=function() return {} end}}) do
    Managers.state.game_mode=owner
    local pending=action(modules[action_root..paths[1]])
    pending:_prepare_shooting(42)
    assert(pending[component_name].shooting_position==shared.position)
    assert(aim.target()==nil)
    commands.dtvr_controller_aim_status()
    assert(echoes[#echoes]:find('mode=nil',1,true))
end
aim.presentation.current_game_mode_name=function() return 'hub' end
commands.dtvr_controller_aim_status()
assert(echoes[#echoes]:find('mode=hub',1,true),'Shared mode helper was ignored')
aim.presentation.current_game_mode_name=function() error('retiring helper') end
commands.dtvr_controller_aim_status()
assert(echoes[#echoes]:find('mode=nil',1,true))
print('ranged_mode_retirement=pass shared_helper stock_fallback protected_lookup status')
-- The next game update renames one more file. The mod says which one, once,
-- and everything after it is still installed: in 1.14 the same case stopped
-- the main chunk, and with it the VR viewer.
for _, case in ipairs({
    {gone = {paths[3]}, named = "action_shoot_projectile"},
    {gone = {flamer, other_flamer}, named = "action_shoot_flamer_gas"},
    {gone = {"action_sweep"}, named = "action_sweep"},
}) do
    absent, errors = {}, {}
    for _, name in ipairs(case.gone) do absent[action_root .. name] = true end
    if case.named ~= "action_shoot_flamer_gas" then absent[action_root .. other_flamer] = true end
    absent[action_root .. other_flamer .. "_burst"] = true
    local expected = 0
    for _, name in ipairs(paths) do
        modules[action_root .. name] = {_prepare_shooting = stock_prepare}
        if not absent[action_root .. name] then expected = expected + 1 end
    end
    local late = "scripts/extension_systems/smart_targeting/player_unit_smart_targeting_extension"
    modules[late] = {}
    local survivor = assert(loadfile(arg[1]))()
    survivor.install(mod, {}, {authoring_enabled = true, last_sequence = 1})
    assert(#errors == 1 and errors[1]:find("missing_class=" .. action_root .. case.named .. " ", 1, true),
        "the missing class is not named exactly once: " .. #errors)
    assert(not errors[1]:find("\n", 1, true), "one line, not a loader trace")
    local hooked = 0
    for _, name in ipairs(paths) do
        if modules[action_root .. name]._prepare_shooting ~= stock_prepare then hooked = hooked + 1 end
    end
    assert(hooked == expected, "a missing class took other weapons with it")
    assert(modules[late].fixed_update, "installation stopped at the missing class")
end
print("ranged_missing_class=pass named_once others_hooked installation_continues")
