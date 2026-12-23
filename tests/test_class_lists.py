"""Offline tests: class scoring lists, Pawn scales and shared watchlist claims. Needs: pip install lupa"""
import os
HERE = os.path.dirname(os.path.abspath(__file__))
from lupa.lua51 import LuaRuntime
def mk(name,cls,points,cfg="{}"):
    L=LuaRuntime(unpack_returned_tuples=True)
    L.execute(r"""
local function any() local t={} return setmetatable(t,{__index=function(s,k) local f=function() return nil end rawset(s,k,f) return f end}) end
frames={}
CreateFrame=function() local f=any(); f.SetScript=function(s,k,fn) s['_'..k]=fn end; frames[#frames+1]=f; return f end
UIParent=any(); C_Timer={After=function() end}
hooksecurefunc=function() end; time=os.time; GetServerTime=function() return NOW or 1000000 end
UnitLevel=function() return 5 end
GetNumTalentTabs=function() return 3 end
GetTalentTabInfo=function(i) return 'x','y',PTS[i] end
IsPlayerSpell=function() return true end
GetInventoryItemLink=function(u,s) return GEAR and GEAR[s] end
ITEMS={[1]={'INVTYPE_2HWEAPON',2,5,{MeleeDps=5,Strength=1}},[2]={'INVTYPE_CHEST',4,3,{Strength=2,Stamina=2}},[3]={'INVTYPE_CHEST',4,2,{Agility=5}}}
local function inst(id) local i=ITEMS[tonumber(id)] if i then return tonumber(id),nil,nil,i[1],nil,i[2],i[3] end end
C_Item={GetItemInfoInstant=inst, GetItemInfo=function(id) return 'I'..id,tostring(id),2,5,1 end, RequestLoadItemDataByID=function() end}
PawnGetItemData=function(l) local i=ITEMS[tonumber(l)] if i then return {Link=l,Stats=i[4]} end end
VIS={}
PawnAddPluginScaleProvider=function(n,l,f) f() end
PawnAddPluginScale=function(p,id,label,c,v) PawnCommon.Scales['"'..p..'":'..id]={Values=v} end
PawnSetScaleVisible=function(n,v) VIS[n]=v or nil end
PawnIsScaleVisible=function(n) return VIS[n]==true end
PawnPlayerFullName='x'
PawnCommon={Scales={}}
for _,c in ipairs{'HUNTER','PALADIN'} do for i=1,3 do PawnCommon.Scales['"Classic":'..c..i]={LocalizedName=c..i,Values={Intellect=1}} end end
AHledgerDB={watch={}}
""")
    L.execute(f"cfg={cfg}; FairPrice={{Config=function() return cfg end}}; FairPricePricing={{Money=tostring}}; PTS={{{points}}}; UnitName=function() return '{name}' end; UnitClass=function() return '{cls}','{cls}',1 end")
    L.execute(open(os.path.join(HERE, '..', 'Gear.lua'), encoding='utf-8').read())
    return L
def vis(L): return sorted(L.eval("(function() local t={} for k in pairs(VIS) do t[#t+1]=k end return table.concat(t,',') end)()").split(','))
P=mk('Bern','PALADIN','0,0,0',"{gearHitBonus=1,gearWatched={},pawnMatch=true}")
for s in ['"Classic":PALADIN1','"Classic":PALADIN2','"Classic":HUNTER1','"Classic":HUNTER2']: P.execute(f"VIS['{s}']=true")
print(P.eval("select(2,FairPrice.Gear.ActiveWeights())"),P.eval("FairPrice.Gear.Unit()"))
assert P.eval("FairPrice.Gear.SyncPawn()") is True; print(vis(P)); assert vis(P)==['"FairPrice":PaladinRetLeveling']
assert P.eval("FairPrice.Gear.HitState().bonus")==0
print('2H score',P.eval("FairPrice.Gear.Score(ITEMS[1][4])"))
P.execute("cfg.pawnMatch=false; FairPrice.Gear.SyncPawn()"); print('off',vis(P)); assert '"Classic":HUNTER1' not in vis(P) and '"Classic":PALADIN1' in vis(P)
P.execute("cfg.pawnMatch=true; PTS={5,0,1}; FairPrice.Gear.ResetWeights()"); print('holy tree:',P.eval("select(2,FairPrice.Gear.ActiveWeights())")); assert P.eval("FairPrice.Gear.SyncPawn()") is False; print(vis(P))
H=mk('Bru','HUNTER','9,0,0',"{gearHitBonus=1}")
for i in '123': H.execute(f"""VIS['"Classic":HUNTER{i}']=true""")
assert H.eval("FairPrice.Gear.SyncPawn()"); print(vis(H)); assert H.eval("FairPrice.Gear.HitState().bonus")==1
assert H.eval("FairPrice.Gear.Score(ITEMS[3][4])")==5
# shared watchlist: hunter wants item 3; the paladin can't use it as an upgrade but must leave it
H.execute("FairPrice.Gear.GainFor=function() return 5 end; FairPrice.Gear.SyncWatchlist({{id=3,gain=5,price=1}})")
P=mk('Bern','PALADIN','0,0,0',"{gearWatchOwner={[3]={Bru=1000000}}}"); P.execute("AHledgerDB.watch={[3]={name='c'}}; FairPrice.Gear.GainFor=function() return 0 end; FairPrice.Gear.SyncWatchlist({{id=2,gain=3,price=1}})")
assert P.eval("AHledgerDB.watch[3]~=nil and AHledgerDB.watch[2]~=nil"); assert H.eval("cfg.gearWatchOwner[3].Bru~=nil")
P.execute("NOW=1000000+40*86400; FairPrice.Gear.SyncWatchlist({{id=2,gain=3,price=1}})"); assert P.eval("AHledgerDB.watch[3]==nil and AHledgerDB.watch[2]~=nil")
print('ALL OK')
