"""Offline tests: class scoring lists, Pawn scales, per-character watchlists and the gear panel. Needs: pip install lupa"""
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
# Each character has its own watchlist; the saved file holds everyone's.
from lupa.lua51 import LuaRuntime as _LR
class Account:
    """Saved data carried from one login to the next, like the game does."""
    def __init__(s, cfg, watch): s.cfg, s.db = cfg, "{watch=%s,watchRemoved={}}" % watch
    def login(s, name, cls, site=''):
        L = mk(name, cls, '0,0,0', s.cfg)
        L.execute("AHledgerDB=" + s.db)
        L.execute(site)                       # what AHledger's sync does at login
        assert L.eval("FairPrice.Gear.SplitWatchlist()"); return L
    def logout(s, L):
        assert L.eval("FairPrice.Gear.MergeWatchlist()")
        L.execute("""function ser(v) if type(v)~='table' then return type(v)=='string' and string.format('%q',v) or tostring(v) end
          local o={} for k,x in pairs(v) do o[#o+1]='['..ser(k)..']='..ser(x) end return '{'..table.concat(o,',')..'}' end""")
        s.cfg, s.db = L.eval("ser(cfg)"), L.eval("ser(AHledgerDB)")
def ids(L, t="AHledgerDB.watch"):
    return L.eval("(function() local o={} for k in pairs(%s) do o[#o+1]=k end table.sort(o) return table.concat(o,',') end)()" % t)
# the old shared list, with who wants what, is divided up
A = Account("{gearWatchOwner={[1]={Bru=1},[2]={Bern=1},[3]={Bru=1,Bern=1}}}", "{[1]={pctBelow=20},[2]={pctBelow=20},[3]={pctBelow=20},[4]={below=5}}")
L = A.login('Bru', 'HUNTER'); assert ids(L) == '1,3,4', ids(L); assert L.eval("cfg.gearWatchOwner==nil and AHledgerDB.watch[4].below==5")
# removing something another character wants must not remove it from the account
L.execute("AHledgerDB.watch[3]=nil; AHledgerDB.watchRemoved[3]=50; AHledgerDB.watch[1]=nil; AHledgerDB.watchRemoved[1]=50; AHledgerDB.watch[5]={}")
A.logout(L); assert ids(L) == '2,3,4,5', ids(L); assert ids(L, "AHledgerDB.watchRemoved") == '1'
L = A.login('Bern', 'PALADIN'); assert ids(L) == '2,3', ids(L); A.logout(L); assert ids(L) == '2,3,4,5'
# /reload keeps the list; a new character starts empty
L = A.login('Bern', 'PALADIN'); assert ids(L) == '2,3'; A.logout(L)
L = A.login('Newbie', 'HUNTER'); assert ids(L) == ''; A.logout(L)
# site: 6 added goes to who logs in, 2 removed comes off Bern's list too
L = A.login('Bru', 'HUNTER', "AHledgerDB.watch[6]={fromSite=true}; AHledgerDB.watch[2]=nil"); assert ids(L) == '4,5,6', ids(L); A.logout(L)
L = A.login('Bern', 'PALADIN'); assert ids(L) == '3', ids(L); A.logout(L)
# AHledger's saved data lost: nobody's list is emptied
A.db = "{watch={}}"; L = A.login('Bru', 'HUNTER'); assert ids(L) == '4,5,6'; A.logout(L); assert ids(L) == '3,4,5,6'
# logging out before the split leaves the saved list alone
L = mk('Bru', 'HUNTER', '0,0,0', A.cfg); L.execute("AHledgerDB=" + A.db); assert L.eval("FairPrice.Gear.MergeWatchlist()") is False
print('watchlists ok')

# The gear panel lists only what this character can use and gains from.
H.execute(open(os.path.join(HERE, '..', 'WatchPanel.lua'), encoding='utf-8').read())
H.execute("""
local G=FairPrice.Gear
for i=10,14 do ITEMS[i]={'INVTYPE_HEAD',4,1,{Agility=1}} end
GAIN={[10]=5,[11]=-4,[12]=6,[13]=0.2}; G.GainFor=function(id) return GAIN[id] end
G.HitRoom=function() return 0 end; G.LowestListed=function() return 10000 end; G.Usable=function() return true end
TIP={[10]={'a','Head','31 Armor'},[11]={'a','Head','31 Armor'},[12]={'a','Head','31 Armor','Requires Engineering (120)'},[13]={'a','Head','31 Armor'},[14]={'a'}}
G.TooltipLines=function(id) return TIP[id] end
GetNumSkillLines=function() return 1 end; GetSkillLineInfo=function() return 'Skinning',false,false,100 end
G.last={list={{id=11,gain=9,price=1,link='[stale]'}}}
AHledgerDB.watch={[10]={},[11]={},[12]={},[13]={},[14]={}}
function panel() local o={} for _,r in ipairs(FairPrice.WatchPanel.Rows()) do o[#o+1]=r.id end table.sort(o) return table.concat(o,',') end
""")
assert H.eval("panel()") == '10,14', H.eval("panel()")   # 14 is still loading
assert H.eval("FairPrice.Gear.MeetsRequirements(12)") is False
# a half-loaded tooltip isn't remembered as "no requirements"
assert H.eval("FairPrice.Gear.MeetsRequirements(14)") is None
H.execute("TIP[14]={'Goggles','Head','31 Armor','Requires Engineering (120)'}"); assert H.eval("FairPrice.Gear.MeetsRequirements(14)") is False
assert H.eval("panel()") == '10'
print('panel ok')
print('ALL OK')
