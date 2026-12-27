-- Synthetic (test) input reaches the game only in a range this process owns.
-- Runs the real input functions of darktidevr.lua against a model of the
-- native readers: a synthetic read answers 4 unless it was permitted first.
bit=require('bit')
local root=assert(arg[1]:match('^(.*[/\\])'))
local file=assert(io.open(arg[1],'r'))
local source=file:read('*all'):gsub('\r\n','\n'); file:close()
local function slice(from,to)
    local first=assert(source:find(from,1,true),from)
    return assert(loadstring(source:sub(first,assert(source:find(to,first+1,true),to)-1),'='..from))
end
local log={}
local function logged(text)
    local count=0
    for _,line in ipairs(log) do if line:find(text,1,true) then count=count+1 end end
    return count
end
local fixed_update
mod={get=function() end,warning=function() end,
    info=function(_,format,...) log[#log+1]=select('#',...)>0 and string.format(format,...) or format end,
    io_dofile=function(_,path) return dofile(root..assert(path:match('([^/]+)$'))..'.lua') end,
    hook=function() end,
    hook_safe=function(_,_,method,callback) if method=='fixed_update' then fixed_update=callback end end}
local context=mod:io_dofile('x/darktidevr_gameplay_context')
presentation={mode=1,gameplay_context=context,gameplay_input_owner={},ads_test_poll=0,
    frame_profile={section=function(_,fn,...) return fn(...) end,frame=function() end},
    is_first_person_body_mode=function() return true end,
    keyboard_mouse_enabled=function() return false end,controllers_disabled=function() return false end,
    hand_aim_usable=function() return true end,
    rotate_controller_movement=function(x,y) return x,y end,
    scan_movement_inventory=function() end,apply_keyboard_mouse_roll_input=function() end,
    online_rules={capture=function() end},
    claim_menu_pointer_sample=function() return true end,menu_input_probe={stage='idle'},
    menu_pointer={values={[0]=1,10,10,100,100,0,0,0,0,0,0,0,0},sequence={[0]=0},timestamp_ns={[0]=0},
        transport_generation_value={[0]=1},transport_generation=0,read_state_v3=true}}
local turning
presentation.apply_controller_turning=function() turning=controller_observation.right_stick_x end
presentation.controller_bindings=mod:io_dofile('x/darktidevr_controller_bindings').install(mod)
presentation.gameplay_input_bindings=presentation.controller_bindings.bindings
presentation.gameplay_buttons=function() return tonumber(controller_observation.gameplay_held[0]) end
controller_observation={gameplay_input_enabled=true,gameplay_input_last_check_t=0,
    gameplay_pressed={[0]=0},gameplay_held={[0]=0},gameplay_released={[0]=0},
    gameplay_sequence={[0]=1},gameplay_movement={[0]=0,[1]=0},gameplay_locomotion_last_frame=0,
    right_stick_x=0,right_stick_y=0,right_aim_usable=true,last_transport_generation=1,
    primary_action_last_check_t=0,authoring_enabled=true,last_sequence=1,right_aim_age_ms=0,
    primary_action_stage='idle'}
local flags={}
Mods={lua={io={open=function(path,access)
    local name=assert(path:match('([^/]+)$'))
    if access=='w' then return {write=function(_,text) flags[name]=text end,close=function() end} end
    if not flags[name] then return nil end
    return {read=function() return flags[name] end,close=function() end}
end}}}
-- The native side, as in src/core/synthetic_input_gate.h.
local synthetic,permitted,permits,physical,press_sequence=true,false,0,0,0
local function admitted()
    if not synthetic then return true end
    local open=permitted; permitted=false
    return open
end
ui_native_capture={
    dtvr_permit_synthetic_input=function(allowed) permitted=allowed==1; permits=permits+1 end,
    dtvr_read_gameplay_input=function(active,_,held,_,_,movement)
        local open=admitted()
        held[0]=open and active==1 and physical or 0
        movement[0],movement[1]=0,open and active==1 and physical~=0 and 1 or 0
        return open and 0 or 4
    end,
    dtvr_read_head_pose=function(values) local open=admitted(); values[0]=open and 1 or 0; return open and 0 or 4 end,
    dtvr_qpc_frequency=function() return 1000000000 end,dtvr_qpc_ticks=function() return 0 end}
presentation.menu_pointer.read_state=function(values,_,sequence)
    if not admitted() then return 4 end
    sequence[0]=sequence[0]+1; values[8]=press_sequence
    return 0
end
head_pose_values,head_pose_sequence={[0]=0},{[0]=0}
local mode,session,manager_error
active_game_mode_name=function()
    local ok,name=pcall(function() return context.game_mode_name(Managers.state.game_mode) end)
    return ok and name or nil
end
local owner={_ephemeral_actions={'action_one_pressed','action_one_release','action_one_hold'},
    _ephemeral_action_cache={},_buffer_index=function() return 1 end,get=function() return true end,
    _action_lookup={move_right=1,move_left=2,move_forward=3,move_backward=4,action_one_hold=5}}
local player={input_handler=owner,player_unit='character'}
owner._player=player
Unit={alive=function(unit) return unit~=nil end}
Managers={ui={using_input=function() return false end},player={local_player=function() return player end},
    state=setmetatable({},{__index=function(_,name)
        if manager_error then error('state retired') end
        if name=='game_mode' then return mode and {game_mode_name=function()
            if mode=='error' then error('mode retiring') end
            return mode
        end} end
        if name=='game_session' then return session end
    end})}
require=function() return {} end
slice('presentation.synthetic_lock = mod:io_dofile(','\n\n')()
slice('function presentation.apply_menu_pointer_probe','\nfunction presentation.scroll_menu_grid')()
slice('function presentation.read_head_pose()','\nfunction presentation.apply_offline_benchmark_spin')()
slice('function presentation.inject_primary_action','\npresentation.controller_bindings')()
slice('function presentation.ads_test_flag','\nfunction presentation.track_aim_down_sights')()
presentation.track_aim_down_sights=function() end
slice('function presentation.inject_ephemeral_action_names','\nfunction presentation.log_unit_pose')()
local lock=presentation.synthetic_lock
-- Other consumers of one input frame; this test is about the mapper's output.
presentation.communication_input={sample=function() return false end,cancel=function() end}
presentation.push_to_talk={sample=function() end,cancel=function() end}
presentation.track_wielded_weapon=function() end
presentation.quick_wield_names=presentation.quick_wield_names or function(names) return names end
presentation.device_wield_precedence=function(pressed) return pressed end

local server={is_server=function() return true end}
local client={is_server=function() return false end}
local input_service={is_null_service=function() return false end}
local input_t=0
local function enter(new_mode,new_session,failing) mode,session,manager_error=new_mode,new_session,failing end
-- One input frame. Returns the press edge, release edge, hold and movement
-- that the game would read.
local function frame(value)
    physical=value; input_t=input_t+1
    -- The camera update's last sample.
    controller_observation.right_stick_x,controller_observation.right_aim_usable=1,true
    owner._ephemeral_action_cache={false,false,false}
    owner._input_cache={{0},{0},{0},{0},{false}}
    presentation.inject_primary_action(owner,input_t,input_service)
    presentation.inject_gameplay_input(owner,input_t,input_service)
    fixed_update(owner,0,0,1,input_service)
    return owner._ephemeral_action_cache[1],owner._ephemeral_action_cache[2],
        owner._input_cache[5][1],owner._input_cache[3][1]
end
local function silent(value,message)
    local pressed,released,held,forward=frame(value)
    assert(not pressed and not released and not held and forward==0 and turning==0 and
        not controller_observation.right_aim_usable,message)
end
local function fires(message)
    frame(0); frame(0); frame(0)
    local pressed,_,held,forward=frame(1)
    assert(pressed and held and forward==1 and turning==1,message)
end
local contexts={
    {'hub','hub',server,reason='game_mode_hub'},{'remote hub','hub',client,reason='game_mode_hub'},
    {'remote mission','coop_complete_objective',client,reason='game_mode_coop_complete_objective'},
    {'local mission','coop_complete_objective',server,reason='game_mode_coop_complete_objective'},
    {'remote range','shooting_range',client,reason='no_local_authority'},
    {'remote training','training_grounds',client,reason='no_local_authority'},
    {'range without a session','shooting_range',nil,reason='no_local_authority'},
    {'range with a retiring session','shooting_range',{is_server=function() error('retiring') end},reason='no_local_authority'},
    {'range with an odd session','shooting_range',{is_server=function() return 1 end},reason='no_local_authority'},
    {'loading',nil,server,reason='no_game_mode'},{'unknown mode','brand_new_mode',server,reason='game_mode_brand_new_mode'},
    {'retiring mode','error',server,reason='no_game_mode'},
    {'failing state','shooting_range',server,true,reason='context_error'}}

for _,range in ipairs({'shooting_range','training_grounds'}) do
    for _,case in ipairs(contexts) do
        local name=case[1]
        enter(range,server); fires(name..': synthetic input did not work in '..range)
        assert(presentation.read_head_pose()==0 and head_pose_values[0]==1)
        -- The context changes while the button is down.
        enter(case[2],case[3],case[4])
        silent(1,name..': a held synthetic button survived the change')
        silent(1,name..': a synthetic hold came back')
        silent(0,name..': releasing made an edge'); silent(1,name..': a new synthetic press fired')
        assert(log[#log]:find('blocked reason='..case.reason,1,true),name..': '..log[#log])
        -- A blocked head stays valid, and still, for the renderer.
        assert(presentation.read_head_pose()==0 and head_pose_values[0]==0,name..': synthetic head moved')
        assert(not presentation.read_menu_pointer().available,name..': synthetic pointer was delivered')
        -- Back in the range, a button held all along is not a new press.
        enter(range,server)
        local pressed,_,held=frame(1)
        assert(not pressed and not held,name..': the held button fired on return')
    end
end
-- The change can also fall between the input sample and a fixed frame.
enter('shooting_range',server); fires('range')
enter('hub',client)
owner._input_cache={{0},{0},{0},{0},{false}}
fixed_update(owner,0,0,2,input_service)
assert(not owner._input_cache[5][1] and owner._input_cache[3][1]==0 and
    not controller_observation.gameplay_input_active and presentation.controller_bindings.held==0 and
    not controller_observation.right_aim_usable,'A fixed frame wrote a stale synthetic hold')
-- One line per change, not per frame.
log={}
for _=1,20 do frame(1); presentation.read_head_pose() end
assert(#log==0,'The lock logs per frame')
enter('shooting_range',server); for _=1,20 do frame(0) end
assert(logged('DARKTIDEVR_SYNTHETIC_INPUT allowed reason=shooting_range')==1 and
    logged('DARKTIDEVR_SYNTHETIC_INPUT')==1)

-- Menu clicks counted while locked out are not replayed later.
press_sequence=5; presentation.read_menu_pointer()
press_sequence=6
local pointer=presentation.read_menu_pointer()
assert(pointer.primary_pressed,'A synthetic click in the range was lost')
presentation.consume_menu_primary(pointer)
enter('hub',client); press_sequence=7
assert(not presentation.read_menu_pointer().primary_pressed)
enter('shooting_range',server)
assert(not presentation.read_menu_pointer().primary_pressed,'A click from the hub was replayed in the range')
press_sequence=8
assert(presentation.read_menu_pointer().primary_pressed); presentation.consume_menu_primary(pointer)

-- Test requests need no controller sample at all, so they ask the lock.
synthetic=false
local function probe_click()
    presentation.menu_input_probe={stage='press',action='pointer_10_10_100_100'}
    local clicked=presentation.read_menu_pointer().primary_pressed
    presentation.consume_menu_primary(pointer)
    return clicked
end
flags['darktidevr_ads_test.flag']='enabled'
for _,case in ipairs(contexts) do
    enter(case[2],case[3],case[4])
    assert(not probe_click() and presentation.menu_input_probe.stage=='idle',case[1]..': pointer probe clicked')
    presentation.ads_test_poll=0
    assert(not presentation.ads_test_flag() and not presentation.ads_test_flag(),case[1]..': test sights were raised')
    flags['darktidevr_primary_action_test.flag']='fire_once'
    controller_observation.primary_action_injected=false
    assert(not frame(0) and not frame(0),case[1]..': one-shot fire request fired')
    enter('shooting_range',server)
    assert(frame(0) and controller_observation.primary_action_stage=='held','One-shot request failed in the range')
    -- The shot is down; losing the range drops it with no release edge.
    enter(case[2],case[3],case[4])
    local pressed,released,held=frame(0)
    assert(not pressed and not released and not held and not controller_observation.primary_action_injected,
        case[1]..': one-shot request outlived the range')
end
enter('shooting_range',server)
assert(probe_click() and presentation.ads_test_flag())
flags={}; presentation.ads_test_poll=0

-- Live input: same result everywhere, and the lock is never consulted.
lock=mod:io_dofile('x/darktidevr_synthetic_lock').install(mod,presentation,function() error('permit asked') end)
presentation.synthetic_lock=lock
lock.allowed=function() error('live input asked the lock') end
log={}
for _,case in ipairs(contexts) do
    if not case[4] then
        enter(case[2],case[3]); fires(case[1]..': live input changed')
        assert(select(2,frame(0)),case[1]..': live release lost')
        assert(presentation.read_head_pose()==0 and head_pose_values[0]==1)
        assert(presentation.read_menu_pointer().available)
    end
end
assert(not lock.seen and logged('DARKTIDEVR_SYNTHETIC')==0)

-- Every call of a native input reader goes through the lock. One that did not
-- would stay blocked, so a miss is a broken test run, not a leak.
for _,call in ipairs({'head_pose','controller_state','menu_pointer_state','gameplay_input','spectator_input'}) do
    for start in source:gmatch('()%f[%w_]dtvr_read_'..call..'[_v23]*%(') do
        local line=source:sub(1,start):match('([^\n]*)$')
        assert(line:match('^%s*int '),'Unguarded native read: '..line)
    end
end
for _,call in ipairs({'read_head_pose_v2','read_state_v2','read_state_v3','pointer.read_state'}) do
    assert(not source:find('%f[%w_]'..call:gsub('%.','%%.')..'%('),'Unguarded native read: '..call)
end
print('synthetic_lock=pass ranges='..2 ..' contexts='..#contexts..' release fixed_frame menu test_requests live')
