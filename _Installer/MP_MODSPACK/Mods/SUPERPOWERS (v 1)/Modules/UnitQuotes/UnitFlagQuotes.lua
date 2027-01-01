--==========================================================
-- UnitFlagQuotes: what a unit says when you hover its flag
-- Local UI only: reads game state, never changes it, no random numbers
-- Edit the lines freely. Tokens filled in by era:
--   {incoming} {news} {healer}   and {city} = capital name
--==========================================================
UnitVoice = {}

local ERA_TOKENS = {
	{ incoming = "arrows",            news = "the next trader", healer = "someone with herbs and a prayer" },
	{ incoming = "bolts and cannon shot", news = "a courier",   healer = "a barber-surgeon" },
	{ incoming = "shellfire",         news = "the mail",        healer = "a medic" },
	{ incoming = "missiles",          news = "the uplink",      healer = "a trauma team" },
}

local Q = {}

--========================= MY UNITS =========================
Q.own = {}
Q.own.land = {
	critical = { "Don't let me die here.",
		"I can't feel my legs. Don't stop for me... but please don't forget me.",
		"There's so much blood. Is it all mine? Tell {city} I held.",
		"Get {healer}. Please. I'm not ready.",
		"If {news} reaches my mother, tell her it was quick. Even if it isn't.",
	},
	surrounded = { "They're everywhere!",
		"They're on every side. Back to back, all of you. Nobody dies alone.",
		"We're cut off. If you have a plan, commander, this is the moment.",
		"I count more of them than us. I stopped counting on purpose.",
	},
	engaged = { "Here they come.",
		"They're right there. I can see his eyes. He looks as scared as I am.",
		"Give the word. My hands will stop shaking once it starts.",
		"Close enough to smell them. Hold... hold...",
	},
	healing = { "Resting. Don't tell anyone.",
		"{healer} says rest. I say the war won't wait, but I'm not arguing.",
		"Clean bandages and a whole night's sleep. I could weep.",
		"It aches, but it's the good kind. The closing-up kind.",
	},
	wounded = { "I've had better days.",
		"It's only a scratch. A deep, ugly, throbbing scratch.",
		"We lost friends back there. I keep turning to tell them things.",
		"I can still fight. Just maybe not twice today.",
	},
	threatened = { "Something's out there.",
		"Scouts say they're close. Nobody is sleeping tonight.",
		"I keep watching that ridge. Something over there is watching back.",
		"Too quiet. I've learned to hate quiet.",
	},
	enemyLand = { "We're not welcome here.",
		"Their fields look like ours. That's the worst part.",
		"A child stared at us from a doorway. I couldn't meet her eyes.",
		"We're a long way inside their borders. Every shadow has a knife.",
	},
	garrisoned = { "The walls will hold.",
		"The walls are solid and the bread is warm. Let them come.",
		"The people bring us food. I will not let them down.",
		"I watch the gate and think about whoever is waiting behind me.",
	},
	farFromHome = { "I miss home.",
		"I've forgotten what the streets of {city} smell like.",
		"We're so far out the stars look wrong.",
		"I wrote home again. No telling when {news} will get through.",
	},
	waiting = { "Watching. Waiting.",
		"Dug in and ready. Waiting is the hardest order you give.",
		"I'll keep watch. Let the others sleep.",
		"Sharpening, cleaning, checking. Anything to keep from thinking.",
	},
	atWar = { "Ready when you are.",
		"They say the war will be over soon. They said that last season.",
		"I fight so my children won't have to. I hope that's how it works.",
		"Point me at them, commander.",
	},
	home = { "Good to be home.",
		"Home soil. I could kiss it, but the others are looking.",
		"Someone's baking nearby. This is what we're guarding.",
		"If nothing needs stabbing today, I'd like to see my family.",
	},
	peace = { "All quiet.",
		"No enemy, no orders, sore feet. A fine day.",
		"We drill, we eat, we complain. Peace suits me.",
		"Wherever you send us, I'd follow. Preferably downhill.",
	},
}
Q.own.sea = {
	critical = { "We're going down!",
		"She's going down by the bow. I can't swim in this, commander.",
		"Water to my waist below decks. We're pumping. It isn't enough.",
		"If the sea takes me, let {city} know we never struck our colours.",
	},
	surrounded = { "Sails on all sides!",
		"Sails on every horizon, and none of them ours.",
		"Boxed in. All hands, and may the deep be merciful.",
	},
	engaged = { "Brace for it!",
		"Enemy alongside! Stand by for {incoming}!",
		"Near enough to read the name on her hull. One of us won't leave.",
	},
	healing = { "Patching the hull.",
		"Patching the hull. I can hear every hammer and love each one.",
		"Calm water, fresh timber and {healer}. She'll live, and so will we.",
	},
	wounded = { "Still afloat.",
		"She's listing, but she's ours and she floats.",
		"We buried three at sea. The deck still looks empty.",
	},
	threatened = { "I don't like these waters.",
		"Lookout swears he saw something out there. I believe him.",
		"Every wave looks like a hull tonight.",
	},
	enemyLand = { "Hostile waters.",
		"Their coast. Their lamps. Their guns, probably.",
		"We're deep in hostile water. Keep your voices down.",
	},
	garrisoned = { "Safe in harbour.",
		"Tied up in harbour. Dry socks and a real bed!",
		"We guard the port. The fishwives wave at us every morning.",
	},
	farFromHome = { "No land for days.",
		"No land for days. I talk to the gulls, and lately they answer.",
		"The charts end somewhere behind us. {city} feels like a story.",
	},
	waiting = { "All quiet on deck.",
		"Riding at anchor, watching the line where sea meets sky.",
		"Night watch. Just me, the creak of her and my worries.",
	},
	atWar = { "Find us a target.",
		"War at sea is weeks of nothing, then the worst hour of your life.",
		"Find us a target. The crew is getting strange.",
	},
	home = { "Home waters.",
		"I can see our own shore. My chest hurts in a good way.",
		"Home waters. Even the storms feel friendlier.",
	},
	peace = { "Fair winds.",
		"Fair wind, full rations, nobody shooting. Is this allowed?",
		"I joined to see the world. Mostly it's water. I love it anyway.",
	},
}
Q.own.air = {
	critical = { "I'm hit bad!",
		"Smoke in the cockpit. I don't know if this crate gets me home.",
		"I'm hit bad. Keep the runway clear and keep talking to me.",
	},
	wounded = { "She's full of holes.",
		"More holes than plane. The ground crew will have words.",
		"Took a beating up there. My hands still won't unclench.",
	},
	spent = { "Done for today.",
		"Tanks dry, guns empty. Let me close my eyes for an hour.",
		"Done for the day. I keep counting who landed after me.",
	},
	intercept = { "Sky's mine.",
		"Circling. Anything that crosses my sky answers to me.",
		"Eyes up, engine warm. Nothing gets to {city} on my watch.",
	},
	atWar = { "Ready for takeoff.",
		"Briefing says it's a simple run. Briefing isn't flying it.",
		"Photo of my family on the panel. Ready when you are.",
		"From up here you can't see faces. Some days I'm grateful.",
	},
	peace = { "Clear skies.",
		"Clear skies and nothing to bomb. I'll take it.",
		"Ran the checks twice. A bored pilot is a living pilot.",
	},
}
Q.own.civilian = {
	critical = { "Help me!", "I'm not a soldier! Please, someone help me!" },
	surrounded = { "Please, don't hurt me.", "Armed men all around. I have a shovel. A SHOVEL." },
	engaged = { "Where is our army?", "He's right there and he has a blade. Where is our army?" },
	wounded = { "I'm hurt.", "I only came here to work. Now I'm bleeding on the job." },
	threatened = { "I need an escort.",
		"I heard war drums. Could we have an escort? Today?",
		"I don't like the look of those riders, commander.",
	},
	atWar = { "Working fast.",
		"There's a war on, so I work fast and look over my shoulder.",
		"My brother went to fight. I keep building for when he's back.",
	},
	farFromHome = { "Strange land, this.", "New land, strange birds. I wonder if anyone here will be kind." },
	peace = { "Honest work.",
		"Honest work and a full stomach. Don't ask for more than that.",
		"Someday someone will walk this road and never know I was here.",
		"I've a blister the size of an olive. Otherwise, wonderful.",
	},
}

--========================= ENEMY UNITS =========================
Q.enemy = {}
Q.enemy.land = {
	critical = {
		"Come on then, you bastard. Finish it. I'll haunt you.",
		"Shit... shit, I'm bleeding out. Enjoy it while you can.",
		"You think this is winning? My brothers will burn your house down.",
	},
	surrounded = {
		"Oh, hell. Fine! Which of you sorry sods dies with me?",
		"All of you against us? Cowards. Absolute bloody cowards.",
	},
	engaged = {
		"I can see you, you pox-ridden goat. Step closer.",
		"Your mothers would be ashamed. Mine sharpened this for me.",
		"Run now, dumbass. I won't ask twice.",
	},
	wounded = {
		"You drew blood. Big deal. I've had worse from my cook.",
		"That stung, you son of a jackal. My turn.",
	},
	threatened = {
		"I smell you out there. Or something died. Probably you.",
		"Keep creeping about, arseholes. We're awake.",
	},
	enemyLand = {
		"Nice farm. Be a shame if some bastard trampled it. Oh. Me.",
		"Your land's a dump and we're taking it anyway.",
	},
	garrisoned = {
		"Break your teeth on these walls, you maggots.",
		"Come knock. We've got boiling oil and no manners.",
	},
	atWar = {
		"Your ruler couldn't lead a dog to a bone.",
		"I marched all this way to piss on your banner.",
		"When this is over I'm taking your chair. The good one.",
	},
}
Q.enemy.sea = {
	critical = {
		"She's sinking, you bastards! I hope you choke on the salvage.",
		"Damn you. Damn your ships. Damn this freezing bloody water.",
	},
	engaged = {
		"Heave to, you bilge rats, or eat {incoming}!",
		"Call that a ship? I've seen better floating in a latrine.",
	},
	wounded = { "One lucky hit and you're crowing. Piss off." },
	enemyLand = { "Lovely coastline. We'll enjoy setting it on fire." },
	atWar = {
		"The sea's ours, you landlubbing shits.",
		"Paddle home before you get hurt.",
	},
}
Q.enemy.air = {
	critical = { "Mayday, damn it! You'll pay for this plane, you swine!" },
	wounded = { "You clipped me. Congratulations, you half-blind idiot." },
	atWar = {
		"Look up, arsehole. That's the last quiet sky you get.",
		"I can see your whole sad little country from here.",
	},
}
Q.enemy.civilian = {
	critical = { "Get away from me, you butchers!" },
	threatened = { "Soldiers. Theirs. Of course. Just bloody perfect." },
	atWar = {
		"I'm not fighting you. I'm just hating you very quietly.",
		"Touch my cart and I'll bite, you thieving bastard.",
	},
}

--======================= NEUTRAL UNITS =======================
Q.neutral = {
	land = {
		critical = { "I won't last. Stranger... will you remember my face?" },
		wounded = { "Rough road. Don't ask." },
		peace = { "We've no quarrel with you. Let's keep it that way.", "Just passing through. Eyes to yourself." },
	},
	sea = { peace = { "Fair winds, stranger. Keep your distance.", "Only fish and trade here. Mostly fish." } },
	air = { peace = { "Routine patrol. Nothing to see, friend." } },
	civilian = { peace = { "Good day! Do you buy, or only stare?", "I don't do politics. I do work." } },
}

--========================== BY ERA ==========================
-- 1 ancient/classical  2 medieval/renaissance  3 industrial/modern  4 atomic and later
local E = { own = {}, enemy = {} }
E.own.land = {
	{ "The elders say the gods march with us. I hope they brought sandals.", "My spearhead is chipped. My father's was too.", "We sang around the fire. One voice was missing." },
	{ "My mail shirt weighs as much as my sins.", "The chaplain blessed us. The mud did not care.", "I was a farmer until the lord came asking." },
	{ "Mud in my boots, mud in my tea. A letter from home keeps me going.", "The whistle blows and we go. I hate that whistle.", "I carry her photograph where the rain can't reach." },
	{ "Satellites see everything except how tired I am.", "Video call dropped before my kid said goodnight.", "Body armour's good. It doesn't stop the dreams." },
}
E.own.sea = {
	{ "My palms are raw from the oar. Row or drown.", "We poured wine to the sea god. He'd better be thirsty." },
	{ "Salt pork and weevils again. I've named the weevils.", "The powder's dry and the captain's nervous." },
	{ "Down in the engine room it's an oven with a war on top.", "Every periscope-shaped thing is a periscope until proven otherwise." },
	{ "Sonar pings all night. I hear them in my sleep.", "Months under steel. I've forgotten what wind feels like." },
}
E.own.air = {
	{}, {},
	{ "Open cockpit, frozen face, and I wouldn't trade it.", "Canvas and wire. My mother thinks I work in an office." },
	{ "At this speed the ground is only a rumour.", "The computer flies it. The guilt is still all mine." },
}
E.enemy.land = {
	{ "I'll wear your teeth on a string, you mud-eater." },
	{ "Your knights smell like wet dogs and lost causes." },
	{ "Keep your head down, you bastard. Or don't. Saves me time." },
	{ "Smile for the drone, arsehole." },
}
E.enemy.sea = {
	{ "Our ram will split your washtub in two." },
	{ "Run out the guns! Send those dogs to the bottom." },
	{ "Fish food. Every last one of you." },
	{ "You're a blip on my screen, and blips get deleted." },
}
E.enemy.air = {
	{}, {},
	{ "Wave at me, you earthbound clod." },
	{ "You won't even hear me, dumbass." },
}

-- Used when profanity is switched off
local CLEAN = {
	bastards = "wretches", bastard = "wretch", Shit = "Gods", shits = "worms", shit = "gods",
	arseholes = "fools", arsehole = "fool", piss = "spit", dumbass = "halfwit", bloody = "cursed",
}

-- When a unit has no lines for its situation, try these in order
local FALLBACK = { "atWar", "peace" }

local function Terrain( name ) return GameInfoTypes[ name ] or -2 end
local TERRAIN_LINES = {
	{ feature = Terrain("FEATURE_JUNGLE"), line = "The jungle is eating my boots, and something is eating me." },
	{ feature = Terrain("FEATURE_MARSH"),  line = "Waist deep in this swamp. The leeches are winning." },
	{ terrain = Terrain("TERRAIN_SNOW"),   line = "I can't feel my fingers. Even the breath freezes." },
	{ terrain = Terrain("TERRAIN_DESERT"), line = "Sand in everything. I'd trade a month's pay for shade." },
}

local function IsHostile( unit, other )
	return Teams[ unit:GetTeam() ]:IsAtWar( other:GetTeam() )
end

-- Tile offsets for the enemy scan, built once: the adjacent ring and the rings out to 3
local ADJACENT, OUTER = {}, {}
for dx = -3, 3 do
	for dy = -3, 3 do
		local distance = math.max( math.abs( dx ), math.abs( dy ), math.abs( dx + dy ) )
		if distance <= 3 then
			local list = distance <= 1 and ADJACENT or OUTER
			list[ #list + 1 ] = { dx, dy }
		end
	end
end

-- Visible hostile fighting units on these tiles, counting no further than limit
local function CountEnemies( unit, plot, activeTeamID, offsets, limit )
	local x, y, count = plot:GetX(), plot:GetY(), 0
	for _, offset in ipairs( offsets ) do
		local p = Map.PlotXYWithRangeCheck( x, y, offset[ 1 ], offset[ 2 ], 3 )
		-- most tiles are empty, so test that first
		local units = p and p:GetNumUnits() or 0
		if units > 0 and p:IsVisible( activeTeamID, false ) then
			for i = 0, units - 1 do
				local other = p:GetUnit( i )
				if other and other:IsCombatUnit() and IsHostile( unit, other )
					and not other:IsInvisible( activeTeamID, false )
				then
					count = count + 1
					if count >= limit then return count end
				end
			end
		end
	end
	return count
end

-- Enemy and neutral orders and capitals are never used, so quotes reveal nothing hidden
local function GetSituation( unit, plot, side, domain, activeTeamID )
	local health = 1 - unit:GetDamage() / unit:GetMaxHitPoints()
	local owner = Players[ unit:GetOwner() ]
	local team = Teams[ unit:GetTeam() ]
	local mine = side == "own"
	if health <= 0.34 then return "critical" end

	if domain == "air" then
		if health <= 0.7 then return "wounded" end
		if mine and unit:GetActivityType() == ActivityTypes.ACTIVITY_INTERCEPT then return "intercept" end
		if mine and unit:IsOutOfAttacks() then return "spent" end
		return team:GetAtWarCount( true ) > 0 and "atWar" or "peace"
	end

	local adjacent = CountEnemies( unit, plot, activeTeamID, ADJACENT, 2 )
	if adjacent >= 2 then return "surrounded" end
	if adjacent == 1 then return "engaged" end
	if mine and unit:GetActivityType() == ActivityTypes.ACTIVITY_HEAL then return "healing" end
	if health <= 0.7 then return "wounded" end
	-- the outer rings are only searched when nothing above has settled it
	if CountEnemies( unit, plot, activeTeamID, OUTER, 1 ) > 0 then return "threatened" end

	local plotOwner = plot:GetOwner()
	if plotOwner >= 0 and team:IsAtWar( Players[ plotOwner ]:GetTeam() ) then return "enemyLand" end
	if plot:IsCity() then return "garrisoned" end
	if mine then
		local capital = owner:GetCapitalCity()
		if capital and Map.PlotDistance( plot:GetX(), plot:GetY(), capital:GetX(), capital:GetY() ) >= 15 then
			return "farFromHome"
		end
		if unit:GetFortifyTurns() > 0 or unit:GetActivityType() == ActivityTypes.ACTIVITY_SENTRY then
			return "waiting"
		end
	end
	if team:GetAtWarCount( true ) > 0 then return "atWar" end
	if plotOwner == unit:GetOwner() then return "home" end
	return "peace"
end

local URGENT = { critical = true, surrounded = true, engaged = true }

--=============== ONE-LINERS FOR THE UNIT PANEL ===============
-- Your units only. Keep each line under about 36 characters.
-- Every list that applies to the unit is mixed together
local P = {}

P.land = {
	critical    = { "Don't let me die here.", "I can't stop the bleeding.", "Tell them I tried.", "Everything's going grey.", "Get me out. Please." },
	surrounded  = { "They're everywhere!", "No way out but through.", "Stand together!", "So this is how it goes.", "Back to back, everyone!" },
	engaged     = { "Here they come.", "I can see their eyes.", "Give the word.", "Hold... hold...", "It's them or us." },
	healing     = { "Resting. Don't tell anyone.", "Stitches and soup.", "It only hurts when I move.", "Give me a little longer.", "Sleep is good medicine." },
	wounded     = { "I've had better days.", "Still standing. Mostly.", "That one's going to scar.", "Limping, not quitting.", "We lost good ones back there." },
	threatened  = { "Something's out there.", "Too quiet.", "Eyes on that treeline.", "I heard drums.", "Sleep light tonight." },
	enemyLand   = { "We're not welcome here.", "Watch every window.", "Their ground. Our blood.", "Don't drink the water.", "Every shadow has a knife." },
	garrisoned  = { "The walls will hold.", "Warm bread and a dry bed.", "Nothing gets past the gate.", "The city sleeps. We don't.", "Guard duty. I'll allow it." },
	farFromHome = { "I miss home.", "Even the stars look odd.", "How far have we come?", "I've forgotten her voice.", "No one here knows my name." },
	atWar       = { "Ready when you are.", "Point me at them.", "For those waiting at home.", "Let's finish this.", "War again. Or still." },
	home        = { "Good to be home.", "Smells like supper.", "I know every stone here.", "Worth fighting for, this." },
	peace       = { "All quiet.", "Sore feet, clear skies.", "Peace suits me.", "Just another march.", "Nothing to report. Good.", "Who's cooking tonight?" },

	spent       = { "I can't take another step.", "Boots off. Finally.", "That's all I have today.", "Wake me at dawn." },
	promotion   = { "I've learned a thing or two.", "Think I've earned something.", "Ready for more, commander." },
	veteran     = { "I've seen worse.", "Stick close, recruit.", "Old scars, old tricks.", "I stopped counting battles." },
	green       = { "Is it always like this?", "I've only trained with sticks.", "Mother packed me a lunch." },
	waiting     = { "Watching. Waiting.", "Dug in and ready.", "My spear and I, all night.", "Let them come to us." },
	alert       = { "I'll wake if anything moves.", "One eye open.", "Nothing gets by me." },
	sleeping    = { "Zzz... five more minutes...", "Dreaming of real food.", "Shh. Sleeping soldier." },
	auto        = { "I know the way. Mostly.", "Making my own mistakes now.", "I'll report back." },
	abroad      = { "Smile. We're guests.", "Strange customs here.", "They're staring at us." },
	embarked    = { "Get me to dry land.", "I think I'm going to be sick.", "Soldiers weren't made to float.", "Is that a shark?" },
	golden      = { "Good times. Even the rations.", "The bards are busy lately." },
	unhappy     = { "Folks back home are grumbling.", "Letters from home sound bitter." },
	hills       = { "Good view from up here.", "My legs hate hills." },
	forest      = { "These woods have ears.", "Birds stopped singing." },
	jungle      = { "Something just bit me.", "Green, wet and hungry." },
	marsh       = { "My boots are full of swamp.", "Leeches. Lovely." },
	desert      = { "Sand in everything.", "Water. Who has water?" },
	snow        = { "Can't feel my toes.", "Cold enough to crack teeth." },
	tundra      = { "Wind cuts right through.", "Nothing grows out here." },
	river       = { "A wash at last!", "Good water here." },

	recon       = { "I'll see what's over there.", "New land, old boots.", "Nobody's mapped this yet.", "Just me and the horizon." },
	melee       = { "Shields up.", "Close enough to shake hands." },
	archer      = { "Count my arrows for me.", "I prefer them far away." },
	mounted     = { "The horses are restless.", "Saddle sore again." },
	siege       = { "Heavy thing. Push harder.", "Show me a wall." },
	armor       = { "It's an oven in here.", "Tracks need grease again." },
	gun         = { "Keep your powder dry.", "Cleaned it twice already." },

	era1        = { "The gods are watching.", "My sandal strap broke.", "Sing something from home." },
	era2        = { "My mail itches.", "The chaplain prays loudly.", "Where's our pay, then?" },
	era3        = { "Mud in my tea again.", "Any post for me?", "I hate that whistle." },
	era4        = { "No signal out here.", "Satellites see all. Say hi.", "Coffee's gone. Morale too." },
}
P.sea = {
	critical    = { "We're going down!", "Water's up to my waist!", "She can't take another hit.", "To the pumps!" },
	surrounded  = { "Sails on all sides!", "Boxed in, lads.", "No sea room left!" },
	engaged     = { "Brace for it!", "Enemy alongside!", "Ready the guns!" },
	healing     = { "Patching the hull.", "Fresh timber, at last.", "Hammering all night." },
	wounded     = { "Still afloat.", "She's listing a bit.", "We buried three at sea." },
	threatened  = { "I don't like these waters.", "Lookout saw something.", "Lanterns out. Quietly." },
	enemyLand   = { "Hostile waters.", "Their guns can reach us.", "Keep your voices down." },
	garrisoned  = { "Safe in harbour.", "Shore leave at last!", "Dry socks. Bliss." },
	farFromHome = { "No land for days.", "Off the edge of the chart.", "I talk to gulls now." },
	atWar       = { "Find us a target.", "Hunting weather.", "Sleep in your boots." },
	home        = { "Home waters.", "I can see our lighthouse." },
	peace       = { "Fair winds.", "Calm as a pond.", "Weevils for supper again.", "Nothing but blue." },

	spent       = { "Sails furled for today.", "Crew's worn out." },
	promotion   = { "The crew's getting good.", "We've earned a new trick." },
	veteran     = { "This old hull's seen it all.", "I've sailed through worse." },
	green       = { "Which side is port again?", "First voyage. First sick." },
	waiting     = { "Riding at anchor.", "Night watch. All still." },
	alert       = { "Lookouts doubled." },
	sleeping    = { "Rocked to sleep." },
	auto        = { "Charting our own course." },
	abroad      = { "Foreign flags ashore." },

	era1        = { "Row or drown.", "Pour wine for the sea god." },
	era2        = { "Salt pork again.", "The captain looks nervous." },
	era3        = { "The engine room's an oven.", "Is that a periscope?" },
	era4        = { "Sonar's pinging all night.", "Forgot what wind feels like." },
}
P.air = {
	critical    = { "I'm hit bad!", "Smoke in the cockpit!", "Losing altitude!" },
	wounded     = { "She's full of holes.", "Ground crew will kill me." },
	spent       = { "Done for today.", "Let me close my eyes." },
	intercept   = { "Sky's mine.", "Circling. Waiting.", "Nothing gets past me." },
	atWar       = { "Ready for takeoff.", "Checked the straps twice.", "Her photo's on the panel.", "Clouds are our friends." },
	peace       = { "Clear skies.", "Bored pilots live longer.", "Fine day for a loop." },
	promotion   = { "I've picked up a new move." },
	veteran     = { "Ace? I don't keep score." },
	green       = { "Ten hours' flying. Total." },
	era3        = { "Frozen face, big grin.", "Canvas, wire and hope." },
	era4        = { "Ground's only a rumour.", "The computer's flying. Mostly." },
}
P.civilian = {
	critical    = { "Help me!", "Please, I have a family!" },
	surrounded  = { "Please, don't hurt me." },
	engaged     = { "Where is our army?", "I only have a shovel!" },
	wounded     = { "I'm hurt.", "I didn't sign up for this." },
	threatened  = { "I need an escort.", "Those aren't our soldiers.", "Can we leave? Now?" },
	enemyLand   = { "We shouldn't be here." },
	atWar       = { "Working fast.", "I keep looking over my back.", "My brother went to fight." },
	garrisoned  = { "Safe behind walls." },
	farFromHome = { "Strange land, this.", "Will anyone follow us here?" },
	home        = { "Good soil here.", "Home before dark, I hope." },
	peace       = { "Honest work.", "Lovely day for it.", "Lunch soon?", "My back says stop." },

	spent       = { "That's me done for today." },
	building    = { "Nearly there. Don't rush me.", "Measure twice, dig once.", "This rock has a grudge.", "Built to last, this one." },
	worker      = { "Where do you want it?", "Shovel's ready.", "Blisters on my blisters." },
	settler     = { "Are we there yet?", "The children are tired.", "Somewhere with fresh water?", "A new home. Imagine it." },
	trade       = { "Buy low, sell high.", "The camels are complaining.", "Goods intact. So far." },
	embarked    = { "Nobody mentioned boats.", "The cargo is wet." },
	golden      = { "Business has never been better." },
	unhappy     = { "People are grumbling." },
	river       = { "Good water for a town." },
	desert      = { "Who'd live out here?" },
	snow        = { "My fingers have gone." },
	jungle      = { "Mosquitoes the size of fists." },
}

--===================== MORE EVERYDAY LINES =====================
local function Extend( pools, extra )
	for key, list in pairs( extra ) do
		pools[ key ] = pools[ key ] or {}
		for _, line in ipairs( list ) do pools[ key ][ #pools[ key ] + 1 ] = line end
	end
end

Extend( Q.own.land, {
	peace       = { "The cook calls this stew. I've filed a formal complaint.", "Someone adopted a goat. It outranks me now.", "I've started carving a spoon. It looks like a club." },
	atWar       = { "I wrote a letter to be sent only if needed. Don't need it.", "Sergeant says stay close. I'm practically in his pocket." },
	home        = { "My old neighbour asked if I've won yet. Working on it.", "I slept under a roof. I'd forgotten roofs." },
	wounded     = { "The bandage is mostly somebody's spare shirt." },
	healing     = { "I've been told to lie still. I'm lying still very angrily." },
	threatened  = { "The dogs won't settle. They know something." },
	enemyLand   = { "Every well gets tested on the newest recruit. Sorry, lad." },
	garrisoned  = { "Children keep asking to hold my sword. Absolutely not." },
	farFromHome = { "I've started naming hills after streets back home." },
	waiting     = { "I've counted the same rock forty times. Still one rock." },
} )
Extend( P.land, {
	peace       = { "The stew fought back.", "We adopted a goat.", "Anyone seen my spoon?" },
	atWar       = { "Boots laced. Let's go.", "Save me a drink after." },
	home        = { "A real roof!", "Mum says I look thin." },
	wounded     = { "Bandage is a spare shirt." },
	healing     = { "Lying still. Angrily." },
	threatened  = { "The dogs won't settle." },
	enemyLand   = { "You drink from the well first." },
	garrisoned  = { "No, kid, you can't hold it." },
	waiting     = { "Same rock. Still there." },
} )

--=============== EMPIRE, WORLD AND LEADER ONE-LINERS ===============
-- Tokens: {leader} {civ} {foe} {tech} {policy} {wonder} {city} {resource}
-- A line whose token is unknown, or that is too long, is skipped
local M = {		-- military units
	war         = { "War with {foe}. So be it.", "{foe} started this. Probably.", "Our whole nation is at war." },
	newWar      = { "War with {foe}? Already?", "I heard the drums. It's {foe}.", "Kiss the family. We're at war." },
	longWar     = { "Will this war ever end?", "I want to go home.", "Make peace, {leader}. Please.", "I forget why we're fighting.", "My son was born. I wasn't there." },
	peaceMade   = { "Peace with {foe}! I can breathe.", "It's over? It's really over?", "Put the swords away. For now." },
	peaceLong   = { "My sword is getting rusty.", "Peace again. Still waiting." },
	yearnWar    = { "Let us at {civ}, {leader}!", "{civ} is asking for it.", "I don't trust {civ}. Strike first.", "One order. Just one.", "Look at them, so smug." },
	friendly    = { "{civ} shares their bread.", "Friendly folk, these." },
	cityState   = { "Our little allies wave at us." },
	denounced   = { "{civ} insulted our {leader}!" },
	happy       = { "Spirits are high back home.", "Everyone's singing lately." },
	unhappy     = { "Folks back home are grumbling.", "Mother says bread costs double." },
	veryUnhappy = { "There's talk of revolt at home.", "Why fight for this misery?" },
	first       = { "Nobody's greater than us!", "Top of the world, we are." },
	top         = { "We're doing well, I hear." },
	last        = { "Even the goats pity us.", "Dead last. Lovely." },
	approve     = { "Long live {leader}!", "I'd follow {leader} anywhere.", "{leader} knows what's what.", "Best ruler we've had." },
	disapprove  = { "{leader} never marches, I see.", "What is {leader} thinking?", "I didn't vote for this.", "Easy orders from a soft throne." },
	rich        = { "Treasury's full. Raise my pay?", "Gold everywhere but my pocket." },
	broke       = { "Where's my pay?", "The coffers are empty, I hear." },
	tech        = { "{tech}! What will they think of?", "Heard we figured out {tech}.", "{tech}? Is it sharp?" },
	policy      = { "{policy}, they call it. Hm.", "New law: {policy}." },
	wonder      = { "We built the {wonder}!", "Have you seen the {wonder}?" },
	otherWonder = { "{civ} got the {wonder}. Pah.", "We wanted the {wonder}..." },
	era         = { "A new age. Same old boots.", "The world is changing fast." },
	golden      = { "A golden age! Drinks all round." },
	cityFounded = { "A new town to guard.", "The map grows. So does my walk.", "Welcome, {city}." },
	cityLost    = { "{city} has fallen.", "We lost {city}...", "I had friends in {city}." },
	cityRazed   = { "{city} is ash now.", "Nothing left of {city}." },
	cityRetaken = { "{city} is ours again!", "Welcome back, {city}." },
	luxury      = { "{resource}! Lovely.", "We have {resource} now.", "Save me some {resource}." },
	strategic   = { "{resource} secured.", "New gear? We have {resource}.", "{resource} at last." },
	wonderTaken = { "The {wonder} is ours now.", "We seized the {wonder}." },
	cityTaken   = { "{city} is ours!", "We took {city}.", "Smoke over {city}." },
	religion    = { "Our faith has a name now.", "Bless us before we march." },
	pantheon    = { "The gods have noticed us." },
	civFallen   = { "{civ} is gone. Just... gone.", "No more {civ}. Strange." },
	otherWar    = { "{civ} is at war. Not our fight.", "Others bleed today, not us." },
	general     = { "The general's watching. Look sharp." },
	comrades    = { "Good to have the lads close.", "Safety in numbers." },
	escort      = { "Stay close, I'll keep you safe." },
	capitalHurt = { "They've hurt our capital!", "The capital! We must go back." },
}
local C = {		-- civilians
	war         = { "War again. Prices will rise." },
	newWar      = { "War with {foe}? Oh no." },
	longWar     = { "I pray for peace, {leader}.", "Too many empty chairs." },
	peaceMade   = { "Peace! I'll plant something." },
	friendly    = { "{civ} traders tip well." },
	yearnWar    = { "Those {civ} stares worry me." },
	happy       = { "Life's good under {leader}." },
	unhappy     = { "Taxes, queues, more queues." },
	veryUnhappy = { "We're one spark from riots." },
	first       = { "We're the envy of the world!" },
	last        = { "Our neighbors laugh at us." },
	approve     = { "Bless you, {leader}." },
	disapprove  = { "{leader} never dug a ditch." },
	tech        = { "{tech} will save my back!" },
	policy      = { "{policy}? More paperwork." },
	wonder      = { "My cousin built the {wonder}!" },
	golden      = { "Never had it so good." },
	cityLost    = { "{city} is gone. Are we next?" },
	cityRazed   = { "They burned {city}." },
	cityTaken   = { "We hold {city} now." },
	cityRetaken = { "{city} is home again." },
	cityFounded = { "Good luck, {city}." },
	luxury      = { "Fresh {resource} at market!", "{resource}! What a treat." },
	strategic   = { "All the talk is {resource}." },
	capitalHurt = { "Is the capital safe?" },
}
-- long versions, for hovering over a flag
local ML = {
	war         = { "We're at war with {foe}. I check my blade more often now.", "{foe} wants a war. I want my bed. Only one of us will be happy." },
	newWar      = { "War with {foe}. The drums started before breakfast.", "So it's {foe} now. Somebody tell my family not to wait up." },
	longWar     = { "This war has outlasted my boots, two sergeants and my patience.", "Make peace, {leader}. Half my old company is only names now." },
	peaceMade   = { "Peace with {foe}. I don't know what to do with my hands.", "It's over with {foe}. I keep listening for horns that won't blow." },
	luxury      = { "We've got {resource} now! I hear the markets back home are packed.", "My mother wrote about the {resource}. She's never been so pleased.", "{resource} for the empire. Any chance some reaches the front?" },
	strategic   = { "{resource} at last. The quartermaster actually smiled.", "They say we've secured {resource}. Someone's getting new equipment.", "With {resource} in hand, I'd hate to be our neighbours." },
	wonder      = { "We built the {wonder}. I told a stranger I once carried stone for it.", "The {wonder} is finished! I want to see it before I die, so no dying.", "Imagine it: the {wonder}, ours. Worth a few cold nights." },
	wonderTaken = { "The {wonder} flies our banner now. The locals won't look at it.", "We hold the {wonder}. It's bigger than in the stories." },
	otherWonder = { "{civ} finished the {wonder} first. Our masons are sulking.", "So {civ} has the {wonder}. We can always go and visit. Armed." },
	cityTaken   = { "{city} is ours. The streets are very quiet.", "We took {city}. I still smell smoke in my cloak.", "They're flying our colours over {city}. Not everyone is cheering." },
	cityRetaken = { "{city} is home again. An old woman kissed my hand.", "We got {city} back. About time." },
	cityLost    = { "{city} has fallen. I had friends on those walls.", "We lost {city}. Nobody around the fire wants to say it.", "I was married in {city}. Whose flag is over it now?" },
	cityRazed   = { "There's nothing left of {city} but ash. I won't forget the smell.", "{city} is gone. I hope whoever ordered it sleeps badly." },
	cityFounded = { "They've founded {city}. One more place worth guarding.", "A new town called {city}. I hear the land is cheap." },
	tech        = { "Our scholars cracked {tech}. I'll believe it when it stops an arrow.", "{tech}, they call it. The young ones won't stop talking about it." },
	golden      = { "A golden age. Even the rations taste of something." },
}
local CL = {		-- civilians
	luxury      = { "{resource} in the market at last! I'm saving up already.", "My neighbour won't stop bragging about our {resource}." },
	strategic   = { "All this talk of {resource}. It usually means war work." },
	wonder      = { "My cousin hauled blocks for the {wonder}. We'll never hear the end of it." },
	cityTaken   = { "We've taken {city}. I wonder what became of people like me." },
	cityRetaken = { "{city} is ours again. There's a lot to rebuild." },
	cityLost    = { "{city} is lost. My sister lived there." },
	cityRazed   = { "They burned {city} to the ground. All that work." },
	cityFounded = { "Off to {city}, some of them. Fresh soil, fresh start." },
	newWar      = { "War with {foe}. Bread will cost double by spring." },
	peaceMade   = { "Peace with {foe}. I can plan past next week again." },
}
local EMPIRE_TAGS = {	-- fixed order, so the same state always gives the same list
	"war", "newWar", "longWar", "peaceMade", "peaceLong", "yearnWar", "friendly", "cityState", "denounced",
	"happy", "unhappy", "veryUnhappy", "first", "top", "last", "approve", "disapprove", "rich", "broke",
	"tech", "policy", "luxury", "strategic", "wonder", "wonderTaken", "otherWonder", "era", "golden", "cityFounded", "cityLost", "cityRazed", "cityTaken", "cityRetaken",
	"religion", "pantheon", "civFallen", "otherWar", "general", "comrades", "escort", "capitalHurt",
}
local LONG_WAR_TURNS = 15
local WONDER_NEWS = true	-- false: no wonder lines and no wonder checks
local NEIGHBOUR_SCAN = false	-- true: lines about friendly, hostile and city-state neighbours (19 tiles)
local EVENT_TURNS = 5		-- how long units keep talking about news

-- Shared by every script that includes this file, so the empire is checked once, not once each
-- memory has one entry per human player; rev goes up when something changes
local function Shared()
	local shared = MapModData.UnitQuotes
	if not shared then
		shared = { memory = {}, rev = 0 }
		MapModData.UnitQuotes = shared
	end
	return shared
end
local g_Lists

local function Text( key ) return Locale.ConvertTextKey( key ) end
local function CivName( id ) return Text( Players[ id ]:GetCivilizationShortDescription() ) end

local function Lists()
	if not g_Lists then
		-- built fully before it is cached, so an error cannot leave half a list behind
		local lists = { techs = {}, policies = {}, wonders = {}, wonderClass = {}, luxuries = {}, strategics = {} }
		for row in GameInfo.Technologies() do lists.techs[ #lists.techs + 1 ] = row end
		for row in GameInfo.Policies() do lists.policies[ #lists.policies + 1 ] = row end
		for row in GameInfo.Buildings() do
			local class = GameInfo.BuildingClasses[ row.BuildingClass ]
			if class and class.MaxGlobalInstances == 1 then
				lists.wonders[ #lists.wonders + 1 ] = row
				lists.wonderClass[ row.ID ] = class.ID
			end
		end
		for row in GameInfo.Resources() do
			local usage = Game.GetResourceUsageType( row.ID )
			if usage == ResourceUsageTypes.RESOURCEUSAGE_LUXURY then
				lists.luxuries[ #lists.luxuries + 1 ] = row
			elseif usage == ResourceUsageTypes.RESOURCEUSAGE_STRATEGIC then
				lists.strategics[ #lists.strategics + 1 ] = row
			end
		end
		g_Lists = lists
	end
	return g_Lists
end

-- Other major civilizations this player has met
local function MetMajors( playerID )
	local team, list = Teams[ Players[ playerID ]:GetTeam() ], {}
	for id = 0, GameDefines.MAX_MAJOR_CIVS - 1 do
		local p = Players[ id ]
		if id ~= playerID and p and p:IsEverAlive() and team:IsHasMet( p:GetTeam() ) then
			list[ #list + 1 ] = id
		end
	end
	return list
end

-- Compare the empire with what was last seen, and note what changed
local function Observe( playerID )
	local player = Players[ playerID ]
	local team = Teams[ player:GetTeam() ]
	local turn = Game.GetGameTurn()
	local shared = Shared()
	local old = shared.memory[ playerID ]
	local new = { turn = turn, rev = shared.rev, known = old and old.known or {}, events = old and old.events or {}, wars = {}, has = {}, cities = {}, peaceSince = turn }

	-- news is only reported once there is something to compare with
	local function News( tag, value )
		if old then new.events[ tag ] = { turn = turn, value = value } end
	end
	-- true when this was not there last time
	local function Gained( key )
		new.has[ key ] = true
		return old and not old.has[ key ]
	end

	local conquered = false
	for city in player:Cities() do
		local key = city:GetX() * 1000 + city:GetY()
		local name = city:GetName()
		new.cities[ key ] = { name = name, razing = city:IsRazing() }
		if old and not old.cities[ key ] then
			local tag = "cityTaken"
			if city:GetOriginalOwner() == playerID then
				tag = city:GetGameTurnFounded() >= old.turn and "cityFounded" or "cityRetaken"
			end
			if tag ~= "cityFounded" then conquered = true end
			News( tag, { city = name } )
		end
	end
	if old then
		local gone
		for key in pairs( old.cities ) do
			if not new.cities[ key ] and ( not gone or key < gone ) then gone = key end
		end
		if gone then
			local city = old.cities[ gone ]
			News( city.razing and "cityRazed" or "cityLost", { city = city.name } )
		end
	end

	local lists = Lists()
	for _, row in ipairs( lists.luxuries ) do
		if player:GetNumResourceTotal( row.ID, true ) > 0 and Gained( "r" .. row.ID ) then
			News( "luxury", { resource = Text( row.Description ) } )
		end
	end
	for _, row in ipairs( lists.strategics ) do
		if player:GetNumResourceTotal( row.ID, true ) > 0 and Gained( "r" .. row.ID ) then
			News( "strategic", { resource = Text( row.Description ) } )
		end
	end
	local techs = team:GetTeamTechs()
	for _, row in ipairs( lists.techs ) do
		local key = "t" .. row.ID
		if not new.known[ key ] and techs:HasTech( row.ID ) then
			new.known[ key ] = true
			News( "tech", Text( row.Description ) )
		end
	end
	for _, row in ipairs( lists.policies ) do
		local key = "p" .. row.ID
		if not new.known[ key ] and player:HasPolicy( row.ID ) then
			new.known[ key ] = true
			News( "policy", Text( row.Description ) )
		end
	end
	local mine = {}
	for _, row in ipairs( WONDER_NEWS and lists.wonders or {} ) do
		if player:GetBuildingClassCount( lists.wonderClass[ row.ID ] ) > 0 then
			mine[ row.ID ] = true
			if Gained( "w" .. row.ID ) then
				local name = Text( row.Description )
				if conquered then
					News( "wonderTaken", { wonder = name } )
				else
					News( "wonder", name )
				end
			end
		end
	end
	if Gained( "era" .. player:GetCurrentEra() ) then News( "era" ) end
	if player:IsGoldenAge() and Gained( "golden" ) then News( "golden" ) end
	if player:HasCreatedPantheon() and Gained( "pantheon" ) then News( "pantheon" ) end
	if player:HasCreatedReligion() and Gained( "religion" ) then News( "religion" ) end

	local met = MetMajors( playerID )
	local alive, fighting = {}, {}
	for _, id in ipairs( met ) do
		local other = Players[ id ]
		if other:IsAlive() then
			new.has[ "alive" .. id ] = true
			alive[ #alive + 1 ] = id
			local otherTeam = other:GetTeam()
			if Teams[ otherTeam ]:GetAtWarCount( true ) > 0 then fighting[ #fighting + 1 ] = id end
			if team:IsAtWar( otherTeam ) then
				new.wars[ id ] = old and old.wars[ id ] or turn
				if old and not old.wars[ id ] then News( "newWar", CivName( id ) ) end
			elseif old and old.wars[ id ] then
				News( "peaceMade", CivName( id ) )
			end
		elseif old and old.has[ "alive" .. id ] then
			News( "civFallen", CivName( id ) )
		end
	end

	-- only civs that are at war can be at war with each other
	for i, id in ipairs( fighting ) do
		for j = i + 1, #fighting do
			local third = fighting[ j ]
			if Teams[ Players[ id ]:GetTeam() ]:IsAtWar( Players[ third ]:GetTeam() )
				and Gained( "x" .. id .. "_" .. third )
			then
				News( "otherWar", CivName( id ) )
			end
		end
	end

	-- a world wonder has one owner: skip ours and unbuilt ones, stop at the first owner
	local CreatedCount = Game.GetBuildingClassCreatedCount
	for _, row in ipairs( WONDER_NEWS and lists.wonders or {} ) do
		local class = lists.wonderClass[ row.ID ]
		if not mine[ row.ID ] and ( not CreatedCount or CreatedCount( class ) > 0 ) then
			for _, id in ipairs( alive ) do
				if Players[ id ]:GetBuildingClassCount( class ) > 0 then
					-- not news when a civ has only just been met
					if Gained( "o" .. id .. "_" .. row.ID ) and old.has[ "alive" .. id ] then
						News( "otherWonder", { civ = CivName( id ), wonder = Text( row.Description ) } )
					end
					break
				end
			end
		end
	end
	if old and next( new.wars ) == nil and next( old.wars ) == nil then new.peaceSince = old.peaceSince end

	shared.memory[ playerID ] = new
	return new
end

local g_Watching = false

local function MarkStale()
	local shared = Shared()
	shared.rev = shared.rev + 1
end

-- The stored snapshot, taken again only for a new turn or after something changed
local function Current( playerID )
	local shared = Shared()
	local memory = shared.memory[ playerID ]
	if not memory or memory.turn ~= Game.GetGameTurn() or memory.rev ~= shared.rev then
		memory = Observe( playerID )
	end
	return memory
end

local function ObserveNow()
	local ok, err = pcall( Current, Game.GetActivePlayer() )
	if not ok then print( "Unit quotes, empire check failed:", err ) end
end

-- Started when the file loads, so news is not missed before the first quote
local function StartWatching()
	if g_Watching then return end
	g_Watching = true
	for _, name in ipairs( { "SerialEventResearchDirty", "EventPoliciesDirty", "WarStateChanged",
			"SerialEventCityCreated", "SerialEventCityCaptured" } ) do
		if Events[ name ] then Events[ name ].Add( MarkStale ) end
	end
	-- every turn, so wars are timed even if no unit is selected
	Events.ActivePlayerTurnStart.Add( ObserveNow )
end

-- Facts that are the same for every unit, kept with the snapshot
local function EmpireFacts( player, memory, turn )
	local found, facts = {}, {}
	facts.found = found

	-- wars: the longest one decides who we name
	local foe, since
	for id = 0, GameDefines.MAX_MAJOR_CIVS - 1 do
		local start = memory.wars[ id ]
		if start and ( not since or start < since ) then foe, since = id, start end
	end
	if foe then
		found.war = true
		facts.foe = CivName( foe )
		found.longWar = turn - since >= LONG_WAR_TURNS
	else
		found.peaceLong = turn - memory.peaceSince >= 30
	end

	facts.happiness = player:GetExcessHappiness()
	found.veryUnhappy = player:IsEmpireVeryUnhappy()
	found.unhappy = facts.happiness < 0 and not found.veryUnhappy
	found.happy = facts.happiness >= 10

	local score, better, alive = player:GetScore(), 0, 0
	for id = 0, GameDefines.MAX_MAJOR_CIVS - 1 do
		local p = Players[ id ]
		if p and p:IsAlive() then
			alive = alive + 1
			if p:GetScore() > score then better = better + 1 end
		end
	end
	if alive >= 3 then
		found.first = better == 0
		found.top = better > 0 and better < alive / 3
		found.last = better == alive - 1
	end

	local gold = player:GetGold()
	found.rich = gold >= 2000
	found.broke = gold < 20 and player:CalculateGoldRate() < 0

	local capital = player:GetCapitalCity()
	found.capitalHurt = capital and capital:GetDamage() > 0
	return facts
end

-- Calls Add( tag, tokens ) for everything about the empire that applies to this unit
local function AddEmpire( unit, plot, domain, Add )
	local playerID = unit:GetOwner()
	local player = Players[ playerID ]
	local team = Teams[ player:GetTeam() ]
	local memory = Current( playerID )
	local turn = Game.GetGameTurn()
	local found = {}
	local tokens = { leader = player:GetName() }
	local names = {}	-- which civ each neighbour tag is about

	local facts = memory.facts
	if not facts then
		facts = EmpireFacts( player, memory, turn )
		memory.facts = facts
	end
	for tag, value in pairs( facts.found ) do found[ tag ] = value end
	tokens.foe = facts.foe
	local foe, happiness = facts.foe, facts.happiness

	-- neighbours: territory within two tiles
	if NEIGHBOUR_SCAN and domain ~= "air" then
		local x, y = plot:GetX(), plot:GetY()
		for dx = -2, 2 do
			for dy = -2, 2 do
				local p = Map.PlotXYWithRangeCheck( x, y, dx, dy, 2 )
				local id = p and p:IsRevealed( player:GetTeam(), false ) and p:GetOwner() or -1
				local other = id >= 0 and id ~= playerID and Players[ id ]
				if other and not team:IsAtWar( other:GetTeam() ) then
					if other:IsMinorCiv() then
						if other:IsAllies( playerID ) or other:IsFriends( playerID ) then found.cityState = true end
					else
						-- only what the diplomacy screen already shows
						local approach = not other:IsHuman() and player:GetApproachTowardsUsGuess( id )
						local denounced = other:IsDenouncingPlayer( playerID )
						if denounced or approach == MajorCivApproachTypes.MAJOR_CIV_APPROACH_HOSTILE
							or approach == MajorCivApproachTypes.MAJOR_CIV_APPROACH_GUARDED
						then
							found.yearnWar = not foe
							if denounced then
								found.denounced = true
								names.denounced = CivName( id )
							end
							names.yearnWar = CivName( id )
						elseif approach == MajorCivApproachTypes.MAJOR_CIV_APPROACH_FRIENDLY then
							found.friendly = true
							names.friendly = CivName( id )
						end
					end
				end
			end
		end
		if found.yearnWar then found.friendly = false end
	end

	local others, civilians = 0, 0
	for i = 0, plot:GetNumUnits() - 1 do
		local u = plot:GetUnit( i )
		if u and u:GetOwner() == playerID and u:GetID() ~= unit:GetID() and not u:IsCombatUnit() then civilians = civilians + 1 end
	end
	for direction = 0, DirectionTypes.NUM_DIRECTION_TYPES - 1 do
		local p = Map.PlotDirection( plot:GetX(), plot:GetY(), direction )
		for i = 0, p and p:GetNumUnits() - 1 or -1 do
			local u = p:GetUnit( i )
			if u and u:GetOwner() == playerID and u:IsCombatUnit() then others = others + 1 end
		end
	end
	if domain == "land" then
		found.escort = civilians > 0
		found.comrades = others >= 3
		found.general = unit:IsNearGreatGeneral()
	end

	-- recent news, with its own names
	local news = {}
	for tag, event in pairs( memory.events ) do
		if turn - event.turn < EVENT_TURNS then
			found[ tag ] = true
			local value, own = event.value, {}
			if type( value ) == "table" then
				for k, v in pairs( value ) do own[ k ] = v end
			elseif tag == "tech" then own.tech = value
			elseif tag == "policy" then own.policy = value
			elseif tag == "wonder" then own.wonder = value
			elseif tag == "newWar" or tag == "peaceMade" then own.foe = value
			elseif tag == "civFallen" or tag == "otherWar" then own.civ = value
			end
			news[ tag ] = own
		end
	end

	-- how this unit feels about its leader
	local mood = 0
	if happiness >= 5 then mood = mood + 1 end
	if happiness < 0 then mood = mood - 2 end
	if found.first or found.cityTaken or found.cityRetaken or found.wonderTaken or found.wonder or found.golden then mood = mood + 1 end
	if found.last or found.longWar or found.broke then mood = mood - 1 end
	if found.cityLost or found.cityRazed then mood = mood - 2 end
	found.approve = mood >= 2
	found.disapprove = mood <= -1

	for _, tag in ipairs( EMPIRE_TAGS ) do
		if found[ tag ] then
			local use = news[ tag ] or { civ = names[ tag ] }
			setmetatable( use, { __index = tokens } )
			Add( tag, use )
			if news[ tag ] then Add( tag, use ) end	-- news comes up twice as often
		end
	end
end

-- Old-fashioned words, and the last era group (1-4) whose units may still say them
local LAST_ERA = {
	sword = 2, swords = 2, spear = 2, spearhead = 2, arrow = 2, arrows = 2, shields = 2, blade = 2,
	stabbing = 2, sticks = 2, drums = 2, horns = 2, powder = 2, boiling = 2,
	oar = 2, sails = 2, sail = 2, timber = 2, weevils = 2, fishwives = 2, camels = 2,
	lanterns = 3, riders = 3, cart = 3,
}
local function Fresh( line, era )
	for word in line:lower():gmatch( "%a+" ) do
		if LAST_ERA[ word ] and era > LAST_ERA[ word ] then return false end
	end
	return true
end

-- Adds the lines from set that apply; a problem here must not lose the other lines
local function AddEmpireLines( unit, plot, domain, set, lines, era )
	local ok, err = pcall( AddEmpire, unit, plot, domain, function( tag, tokens )
		for _, line in ipairs( set[ tag ] or {} ) do
			local known = true
			line = line:gsub( "{(%a+)}", function( key )
				local value = tokens[ key ]
				if not value then known = false end
				return value
			end )
			if known and Fresh( line, era ) then lines[ #lines + 1 ] = line end
		end
	end )
	if not ok then print( "Unit quotes, empire lines failed:", err ) end
end

--======================== MODERN UNITS ========================
-- More lines for industrial/modern (3) and atomic or later (4) units
local function Append( list, extra )
	for _, line in ipairs( extra ) do list[ #list + 1 ] = line end
end
Append( P.land.era3, { "Check your rifle.", "Radio's all static." } )
Append( P.land.era4, { "Drone overhead. Ours, I hope.", "Night vision's on.", "GPS says we're here. Allegedly." } )
Append( P.sea.era3, { "Boilers at full steam.", "Radio room's busy tonight." } )
Append( P.sea.era4, { "Radar's clean. For now.", "Missile tubes checked.", "Contact on the scope?" } )
Append( P.air.era3, { "Radio check. Loud and clear." } )
Append( P.air.era4, { "Radar lock is a rude noise.", "Fuel good, missiles armed." } )
Append( E.own.land[ 3 ], { "Cleaned my rifle again. It's the one thing out here I can fix." } )
Append( E.own.land[ 4 ], { "There's a drone overhead. I keep hoping it's one of ours." } )
Append( E.own.sea[ 3 ], { "The radio crackles all night. I keep waiting to hear our name." } )
Append( E.own.sea[ 4 ], { "Radar sweeps round and round. I see it when I close my eyes.",
	"One key turns and the missiles fly. I try not to think about it." } )

--======================= EMOTIONAL LINES =======================
-- Your units only: domain, then old (eras 1-2) or modern (3-4), then situation
-- SHORT is for the unit panel (about 36 characters), LONG for the flag
local SHORT, LONG = { land = {}, sea = {}, air = {} }, { land = {}, sea = {}, air = {} }

SHORT.land.old = {
	critical    = { "I don't want to die.", "Mother... I'm so cold." },
	surrounded  = { "Gods, I'll never see them again." },
	engaged     = { "My hands won't stop shaking.", "I can't do this. I can't." },
	wounded     = { "I just want to go home." },
	farFromHome = { "Does my daughter still know me?" },
	atWar       = { "Who'll bring in the harvest?" },
	waiting     = { "I keep seeing her at the door." },
}
SHORT.land.modern = {
	critical    = { "I don't want to die.", "Medic! Please, I'm scared!" },
	surrounded  = { "I'm not going to make it home." },
	engaged     = { "I can't stop shaking.", "I can't move. I'm terrified." },
	wounded     = { "I just want to go home." },
	farFromHome = { "Does my daughter still know me?" },
	atWar       = { "I promised Mum I'd come back." },
	waiting     = { "I've read her letter ten times." },
}
SHORT.sea.old = {
	critical    = { "I can't swim! Help me!" },
	surrounded  = { "The sea will be our grave." },
	engaged     = { "I'm so frightened, captain." },
	wounded     = { "Turn her for home. Please." },
	farFromHome = { "My boy will have grown." },
	atWar       = { "Will she wait for me?" },
}
SHORT.sea.modern = {
	critical    = { "I don't want to drown down here." },
	surrounded  = { "We're never getting home." },
	engaged     = { "Incoming! Oh God, oh God." },
	wounded     = { "I just want my family." },
	farFromHome = { "I missed his first steps." },
	atWar       = { "I hope they're sleeping safe." },
}
SHORT.air.modern = {
	critical    = { "I don't want to die up here!", "Tell my family I love them." },
	wounded     = { "Just get me home. Please." },
	intercept   = { "My heart won't slow down." },
	atWar       = { "I'm scared every single time." },
	peace       = { "I miss my kids." },
}

LONG.land.old = {
	critical    = { "I don't want to die in this field. Somebody hold my hand." },
	surrounded  = { "I'm so afraid. I only wanted to see {city} once more." },
	engaged     = { "I've never been this frightened. My legs won't obey me." },
	wounded     = { "Let me go home. I've bled enough to earn my own hearth." },
	farFromHome = { "My little girl was learning to walk when I left." },
	atWar       = { "My wife didn't cry until she thought I couldn't see." },
	waiting     = { "I close my eyes and I'm at my mother's table again." },
}
LONG.land.modern = {
	critical    = { "I don't want to die. Please, keep talking to me." },
	surrounded  = { "I keep thinking about my kids. I can't die here." },
	engaged     = { "I'm terrified. Every shot sounds like it has my name." },
	wounded     = { "I want to go home. I don't care who wins any more." },
	farFromHome = { "My daughter asked when I'm coming home. I said soon." },
	atWar       = { "I promised Mum I'd come back. I'm trying to keep it." },
	waiting     = { "Her letter's falling apart from being unfolded so often." },
}
LONG.sea.old = {
	critical    = { "The water's so cold. I don't want the deep to take me." },
	surrounded  = { "We'll never see {city} again, will we?" },
	engaged     = { "I'm shaking so badly I can barely hold the rope." },
	wounded     = { "Turn her homeward, captain. I want to see my children." },
	farFromHome = { "My son won't remember my face by the time we land." },
	atWar       = { "She waved until the harbour was gone. I still see it." },
}
LONG.sea.modern = {
	critical    = { "We're flooding and the hatch is stuck. I'm so scared." },
	surrounded  = { "I recorded a message for home, just in case." },
	engaged     = { "Alarms everywhere. I can't think. I just want to live." },
	wounded     = { "I want dry land and my family. Nothing else." },
	farFromHome = { "I watched my baby's first steps on a tiny screen." },
	atWar       = { "I hope they're asleep and not watching the news." },
}
LONG.air.modern = {
	critical    = { "Controls are gone. I don't want to die up here." },
	wounded     = { "Please, just let me reach the runway. They're waiting." },
	intercept   = { "My mouth is dry and my heart won't slow down." },
	atWar       = { "I kissed them goodbye as if I'd be back by supper." },
	peace       = { "I fly over towns and wonder what my kids are doing." },
}

-- Motivation, revenge, survival, loss, bond and frustration
Extend( SHORT.land.old, {
	atWar = { "For home! Forward!", "Why must we wait to march?" },
	enemyLand = { "They burned ours. Their turn now." },
	critical = { "Not today. Crawl. Keep crawling." },
	wounded = { "His bedroll is still empty." },
	surrounded = { "Brothers, I'm with you to the end." },
	farFromHome = { "All this walking, and for what?" },
} )
Extend( SHORT.land.modern, {
	atWar = { "We've got this. Move out!", "Hurry up and wait. Again." },
	enemyLand = { "This is for the ones we lost." },
	critical = { "Stay awake. Stay alive." },
	wounded = { "I still have his dog tags." },
	surrounded = { "Nobody gets left behind." },
	farFromHome = { "Who drew up these orders?" },
} )
Extend( SHORT.sea.old, {
	atWar = { "Pull together, lads!", "No wind, no orders, no rum." },
	enemyLand = { "They sank our sister ship. Remember." },
	critical = { "Grab anything that floats!" },
	wounded = { "We gave him to the sea." },
	surrounded = { "Shipmates to the last." },
} )
Extend( SHORT.sea.modern, {
	atWar = { "Crew's ready. Let's do this.", "Another drill? Really?" },
	enemyLand = { "Payback for our sister ship." },
	critical = { "Seal it off! We can still make it!" },
	wounded = { "His bunk is still made." },
	surrounded = { "We stick together down here." },
} )
Extend( SHORT.air.modern, {
	atWar = { "Wheels up. Let's make it count." },
	wounded = { "Stay in the air. Just stay up." },
	intercept = { "That one's for my wingman." },
	spent = { "One empty chair at debrief." },
	peace = { "Grounded by paperwork. Typical." },
} )

Extend( LONG.land.old, {
	atWar = { "Stand tall! Our children will sing of what we do here." },
	enemyLand = { "They killed my brother. I'll not leave until they answer for it." },
	critical = { "Get up. Get up. I swore I'd see another spring." },
	wounded = { "We shared bread this morning. I still saved him half." },
	surrounded = { "You stood by me in the mud. I'll not leave you now." },
	farFromHome = { "March here, march there. Does anyone know why?" },
} )
Extend( LONG.land.modern, {
	atWar = { "We trained for this. Heads up, we're going to make it count." },
	enemyLand = { "They took my best friend. I haven't forgotten a single face." },
	critical = { "Keep pressure on it. I'm not dying in this ditch." },
	wounded = { "I keep saving him a seat. I know he's not coming." },
	surrounded = { "I've got your back. You've got mine. That's enough." },
	farFromHome = { "New orders, then newer orders. Nobody upstairs has a clue." },
} )
Extend( LONG.sea.old, {
	atWar = { "Put your backs into it! Glory's waiting past that horizon." },
	enemyLand = { "They let our friends drown. We'll not forget their flag." },
	critical = { "Bail, damn you, bail! We are not sinking today." },
	wounded = { "His hammock still swings. Nobody will take it down." },
} )
Extend( LONG.sea.modern, {
	atWar = { "Every station manned. This crew doesn't miss." },
	enemyLand = { "Our sister ship went down near here. We're settling that." },
	critical = { "Shut the hatch and keep pumping. We're getting out of this." },
	wounded = { "We played cards every night. Now there's an empty stool." },
} )
Extend( LONG.air.modern, {
	atWar = { "Fuelled, armed and focused. Let's bring everyone home." },
	wounded = { "Come on, old girl. One more mile and we both live." },
	intercept = { "My wingman never came back. I'm watching for whoever did it." },
	spent = { "His locker is next to mine. I can't open my own." },
	peace = { "Trained for years to sit on the tarmac. Marvellous." },
} )

local function Feelings( set, domain, era, situation )
	local ages = set[ domain ]
	if not ages then return {} end	-- civilians
	-- there are no ancient aircraft, so air always uses the modern lines
	local age = ( era <= 2 and ages.old ) or ages.modern
	return age[ situation ] or {}
end

--========================== THEMES ==========================
-- { panel line, flag line }. Land and sea combat units of yours only
local THEMES = {
	gallows = { { "Good news: the leg stopped hurting.", "Good news: my leg stopped hurting. Bad news: it's over there." },
		{ "At least I won't owe him that money.", "Look on the bright side. I'll never pay back the sergeant." } },
	superstition = { { "Don't whistle. Just don't.", "Don't whistle. The last man who whistled isn't here." },
		{ "Where's my lucky button?", "I've lost my lucky button. Of all days." } },
	respect = { { "They didn't run. Brave devils.", "They didn't run. I hate to say it, but I admired that." } },
	guilt = { { "I saw his face.", "I saw his face as he fell. I can't stop seeing it." },
		{ "Someone's waiting for him too.", "Someone is waiting for him, the way someone waits for me." } },
	veteran = { { "Keep your socks dry, kid.", "Listen, kid. Keep your socks dry and your head down." },
		{ "Will anyone carve our names?", "When this is over, will anyone carve our names anywhere?" } },
	rookie = { { "Is it supposed to be this loud?", "Nobody told me it would be this loud. Is it always?" } },
	homecoming = { { "Everyone's laughing. I forgot how.", "Back home everyone's laughing. I've forgotten how to join in." } },
	landMascot = { { "Has anyone fed the dog?", "The dog followed us again. If anything happens to him..." } },
	seaMascot = { { "The ship's cat is missing.", "The ship's cat is missing and nobody will sleep until she's found." } },
	newWeapons = { { "What is that thing?!", "What is that thing? Nothing we carry will even scratch it!" },
		{ "How do we fight that?", "They fight with thunder and iron. How do we fight that?" } },
	orders = { { "Same hill. Third time.", "We've taken the same hill three times. Why did we give it back?" } },
	letter1 = { { "Dear Anna, I'll be home soon.", "Dear Anna, the food's fine and I'll be home before you know it." } },
	letter2 = { { "Dear Anna, I lied about the food.", "Dear Anna, I lied about the food. And about being home soon." } },
	letter3 = { { "Dear Anna, don't wait up.", "Dear Anna, I'm not the man who left. Will you still know me?" } },
}

-- A visible enemy 1 tile away from an industrial or later empire
local function AdvancedEnemyNear( unit, plot )
	local team = Teams[ unit:GetTeam() ]
	for dx = -1, 1 do
		for dy = -1, 1 do
			local p = Map.PlotXYWithRangeCheck( plot:GetX(), plot:GetY(), dx, dy, 1 )
			if p and p:IsVisible( unit:GetTeam(), false ) then
				for i = 0, p:GetNumUnits() - 1 do
					local u = p:GetUnit( i )
					if u and u:IsCombatUnit() and team:IsAtWar( u:GetTeam() ) and not u:IsInvisible( unit:GetTeam(), false )
						and Players[ u:GetOwner() ]:GetCurrentEra() >= 4
					then
						return true
					end
				end
			end
		end
	end
	return false
end

--===================== NEIGHBOURS AND FOES =====================
-- {civ} is the civilization nearby. Same { panel, flag } layout as THEMES
local BORDER = {
	{ "That's {civ} over there.", "That's {civ} across the border. Everyone look friendly." },
	{ "{civ} is watching us.", "Sentries from {civ} are watching us. We're watching back." },
	{ "Wonder what {civ} eats.", "I can smell cooking from {civ}. Would it be rude to ask?" },
}
local FIGHTING = {
	{ "Hold against {civ}!", "{civ} came for a fight. Let's not disappoint them." },
	{ "{civ} will remember us.", "Whatever happens, {civ} will remember who stood here." },
}
local FOE = {	-- one line for each civilization you fight
	AMERICA = "Their anthem won't save them.",
	ARABIA = "Watch the desert flank.",
	ASSYRIA = "Their siege towers are no joke.",
	AUSTRIA = "They'd rather marry than fight.",
	AZTEC = "They want captives. Not me.",
	BABYLON = "Clever people. Dangerous walls.",
	BRAZIL = "They dance after wars. Can we too?",
	BYZANTIUM = "Watch out for their fire.",
	CARTHAGE = "They cross mountains. Stay sharp.",
	CELTS = "Hear that war cry? Hold firm.",
	CHINA = "Their generals have read every book.",
	DENMARK = "They come from the sea. Look back.",
	EGYPT = "They'll build a monument to this.",
	ENGLAND = "Watch for longbows. Or worse.",
	ETHIOPIA = "They fight hardest at home.",
	FRANCE = "They fight with flair. Annoying.",
	GERMANY = "Drilled, punctual and angry.",
	GREECE = "Their allies will hear about this.",
	HUNS = "Guard the walls. They love walls.",
	INCA = "They own these hills.",
	INDIA = "So many of them. Stay calm.",
	INDONESIA = "Every island hides a fleet.",
	IROQUOIS = "The forest is on their side.",
	JAPAN = "Wounded, they only fight harder.",
	KOREA = "Their scholars built nasty things.",
	MAYA = "They've counted our days already.",
	MONGOL = "Horsemen. Never chase them.",
	MOROCCO = "Their caravans see everything.",
	NETHERLANDS = "Mind the marshes. They love them.",
	OTTOMAN = "Their guns are enormous.",
	PERSIA = "Their golden age ends here.",
	POLAND = "Beware the winged horsemen.",
	POLYNESIA = "They navigate by stars. We're lost.",
	PORTUGAL = "They've mapped us already.",
	ROME = "Break their line. Easier said.",
	RUSSIA = "Winter fights for them.",
	SHOSHONE = "They know every trail.",
	SIAM = "Elephants. Don't stand in front.",
	SONGHAI = "Fast raiders. Guard the baggage.",
	SPAIN = "All this for their gold?",
	SWEDEN = "Cold steel and colder weather.",
	VENICE = "They'd buy us if they could.",
	ZULU = "Watch the horns of their line.",
}

-- The closest major civ: an enemy unit or land, else a neighbour's border
local function CivNear( unit, plot )
	local teamID = unit:GetTeam()
	local team = Teams[ teamID ]
	local foe, foeRange, neighbour, range = nil, 2, nil, 2
	local function Check( id, distance )
		local other = id >= 0 and id ~= unit:GetOwner() and Players[ id ]
		if not other or other:IsMinorCiv() or other:IsBarbarian() or not team:IsHasMet( other:GetTeam() ) then return end
		if team:IsAtWar( other:GetTeam() ) then
			if distance < foeRange then foe, foeRange = other, distance end
		elseif distance < range then
			neighbour, range = other, distance
		end
	end
	for dx = -1, 1 do
		for dy = -1, 1 do
			local p = Map.PlotXYWithRangeCheck( plot:GetX(), plot:GetY(), dx, dy, 1 )
			if p and p:IsRevealed( teamID, false ) then
				local distance = Map.PlotDistance( plot:GetX(), plot:GetY(), p:GetX(), p:GetY() )
				Check( p:GetOwner(), distance )
				if p:IsVisible( teamID, false ) then
					for i = 0, p:GetNumUnits() - 1 do
						local u = p:GetUnit( i )
						if u and u:IsCombatUnit() and not u:IsInvisible( teamID, false ) then Check( u:GetOwner(), distance ) end
					end
				end
			end
		end
	end
	return foe, neighbour
end

local function AddCivLines( unit, plot, column, lines )
	local foe, neighbour = CivNear( unit, plot )
	local other = foe or neighbour
	if not other then return end
	local name = Locale.ConvertTextKey( other:GetCivilizationShortDescription() )
	for _, pair in ipairs( foe and FIGHTING or BORDER ) do
		lines[ #lines + 1 ] = ( pair[ column ]:gsub( "{civ}", function() return name end ) )
	end
	if foe then
		local info = GameInfo.Civilizations[ foe:GetCivilizationType() ]
		local line = info and FOE[ ( info.Type:gsub( "^CIVILIZATION_", "" ) ) ]
		if line then lines[ #lines + 1 ] = line end
	end
end

-- column 1: panel, column 2: flag
local function AddThemes( unit, plot, domain, era, situation, column, lines )
	if ( domain ~= "land" and domain ~= "sea" ) or unit:IsEmbarked() then return end
	local function Add( tag )
		for _, pair in ipairs( THEMES[ tag ] ) do lines[ #lines + 1 ] = pair[ column ] end
	end
	local ok, err = pcall( function()
		if situation == "critical" or situation == "surrounded" or situation == "wounded" then Add( "gallows" ) end
		if situation == "engaged" or situation == "threatened" then Add( "superstition" ) end
		if era <= 2 and Teams[ unit:GetTeam() ]:GetAtWarCount( true ) > 0 and AdvancedEnemyNear( unit, plot ) then
			Add( "newWeapons" )
		end
		if situation ~= "critical" then AddCivLines( unit, plot, column, lines ) end
		if URGENT[ situation ] then return end

		-- attacked this turn
		if unit.IsOutOfAttacks and unit:IsOutOfAttacks() then Add( "respect" ); Add( "guilt" ) end
		local level = unit:GetLevel()
		if level >= 4 then Add( "veteran" ) end
		if level <= 1 then Add( "rookie" ) end
		if level >= 3 and plot:GetOwner() == unit:GetOwner() then Add( "homecoming" ) end
		Add( domain == "land" and "landMascot" or "seaMascot" )

		-- the letters and the doubts follow your longest war
		local since
		for _, turn in pairs( Current( unit:GetOwner() ).wars ) do
			if not since or turn < since then since = turn end
		end
		if since then
			local length = Game.GetGameTurn() - since
			Add( length >= 40 and "letter3" or length >= LONG_WAR_TURNS and "letter2" or "letter1" )
			if length >= LONG_WAR_TURNS then Add( "orders" ) end
		end
	end )
	if not ok then print( "Unit quotes, theme lines failed:", err ) end
end

local function PanelLine( unit, plot, domain, era, situation, fits )
	local owner = Players[ unit:GetOwner() ]
	local pools = P[ domain ]
	local lines = {}
	local function Add( tag, applies )
		if applies and pools[ tag ] then
			for _, line in ipairs( pools[ tag ] ) do
				if Fresh( line, era ) then lines[ #lines + 1 ] = line end
			end
		end
	end
	local function IsType( key, name ) return key == GameInfoTypes[ name ] end

	if unit:IsEmbarked() and situation ~= "critical" then
		Add( "embarked", true )
	end
	if #lines == 0 then
		Add( situation, true )
	end
	if not unit:IsEmbarked() then
		for _, line in ipairs( Feelings( SHORT, domain, era, situation ) ) do lines[ #lines + 1 ] = line end
	end
	AddThemes( unit, plot, domain, era, situation, 1, lines )
	-- in a crisis the everyday lines below are left out
	if not ( URGENT[ situation ] or unit:IsEmbarked() ) then
		local activity = unit:GetActivityType()
		local level = unit:GetLevel()
		local feature, terrain = plot:GetFeatureType(), plot:GetTerrainType()
		local combat = unit:GetUnitCombatType()
		local kind = unit:GetUnitType()
		local plotOwner = plot:GetOwner()
		local military = domain ~= "civilian"

		Add( "spent", unit:MovesLeft() == 0 )
		Add( "promotion", unit:IsPromotionReady() )
		Add( "veteran", military and level >= 4 )
		Add( "green", military and level <= 1 )
		Add( "waiting", unit:GetFortifyTurns() > 0 )
		Add( "alert", activity == ActivityTypes.ACTIVITY_SENTRY )
		Add( "sleeping", activity == ActivityTypes.ACTIVITY_SLEEP and unit:GetFortifyTurns() == 0 )
		Add( "auto", unit:IsAutomated() )
		Add( "abroad", plotOwner >= 0 and plotOwner ~= unit:GetOwner() and situation ~= "enemyLand" )
		Add( "building", unit:GetBuildType() ~= -1 )
		Add( "worker", IsType( kind, "UNIT_WORKER" ) )
		Add( "settler", unit:IsFound() )
		Add( "trade", unit:IsTrade() )
		Add( "golden", owner:IsGoldenAge() )
		Add( "unhappy", owner:IsEmpireUnhappy() )
		if domain == "land" or domain == "civilian" then
			Add( "hills", plot:IsHills() )
			Add( "river", plot:IsRiver() )
			Add( "forest", IsType( feature, "FEATURE_FOREST" ) )
			Add( "jungle", IsType( feature, "FEATURE_JUNGLE" ) )
			Add( "marsh", IsType( feature, "FEATURE_MARSH" ) )
			Add( "desert", IsType( terrain, "TERRAIN_DESERT" ) )
			Add( "snow", IsType( terrain, "TERRAIN_SNOW" ) )
			Add( "tundra", IsType( terrain, "TERRAIN_TUNDRA" ) )
		end
		if domain == "land" then
			for _, class in ipairs( { "RECON", "MELEE", "ARCHER", "MOUNTED", "SIEGE", "ARMOR", "GUN" } ) do
				Add( class:lower(), IsType( combat, "UNITCOMBAT_" .. class ) )
			end
		end
		Add( "era" .. era, true )

		AddEmpireLines( unit, plot, domain, domain == "civilian" and C or M, lines, era )
	end
	if #lines == 0 then Add( "atWar", true ) end
	if #lines == 0 then Add( "peace", true ) end
	if #lines == 0 then return nil end

	-- steps through the whole list turn by turn, with no random numbers
	local start = ( Game.GetGameTurn() + unit:GetID() + #situation ) % #lines
	for i = 0, #lines - 1 do
		local line = lines[ ( start + i ) % #lines + 1 ]
		if fits( line ) then return line end
	end
	return lines[ start + 1 ]
end

-- Returns the line a unit says. The same unit, turn and situation give the same line
-- fits( text ) is given by the unit panel: your units then use the one-liners above
local function BuildQuote( unit, activePlayerID, allowProfanity, fits )
	local plot = unit:GetPlot()
	if not plot then return nil end
	local activeTeamID = Players[ activePlayerID ]:GetTeam()
	local owner = Players[ unit:GetOwner() ]

	local side = "neutral"
	if unit:GetOwner() == activePlayerID then
		side = "own"
	elseif Teams[ activeTeamID ]:IsAtWar( unit:GetTeam() ) then
		side = "enemy"
	end

	local domain = "land"
	if unit:GetDomainType() == DomainTypes.DOMAIN_AIR then
		domain = "air"
	elseif not unit:IsCombatUnit() then
		domain = "civilian"
	elseif unit:GetDomainType() == DomainTypes.DOMAIN_SEA then
		domain = "sea"
	end

	local era = math.floor( math.min( owner:GetCurrentEra(), 7 ) / 2 ) + 1
	local situation = GetSituation( unit, plot, side, domain, activeTeamID )
	if fits and side == "own" then
		return PanelLine( unit, plot, domain, era, situation, fits )
	end
	local pools = Q[ side ][ domain ]

	local lines = {}
	local function Add( list )
		for _, line in ipairs( list or {} ) do
			if Fresh( line, era ) then lines[ #lines + 1 ] = line end
		end
	end
	Add( pools[ situation ] )
	for _, key in ipairs( FALLBACK ) do
		if #lines == 0 then Add( pools[ key ] ) end
	end
	if side == "own" then
		Add( Feelings( LONG, domain, era, situation ) )
		AddThemes( unit, plot, domain, era, situation, 2, lines )
	end
	if not URGENT[ situation ] then
		Add( E[ side ] and E[ side ][ domain ] and E[ side ][ domain ][ era ] )
		if side == "own" and domain == "land" and not unit:IsEmbarked() then
			for _, t in ipairs( TERRAIN_LINES ) do
				if plot:GetFeatureType() == t.feature or plot:GetTerrainType() == t.terrain then
					lines[ #lines + 1 ] = t.line
				end
			end
		end
	end
	if side == "own" and domain == "land" and unit:IsEmbarked() and not URGENT[ situation ] then
		lines = { "Get me to dry land.", "I'm a soldier, not a sailor. I've fed the fish twice.", "Packed in like salted fish. Get me to dry land.", "If they find us out here, we can't even fight back." }
	end
	if side == "own" and not URGENT[ situation ] then
		AddEmpireLines( unit, plot, domain, domain == "civilian" and CL or ML, lines, era )
	end
	if #lines == 0 then return nil end

	local hash = unit:GetOwner() * 31 + unit:GetID() * 7 + Game.GetGameTurn() * 13 + #situation
	local capital = owner:GetCapitalCity()
	local tokens = ERA_TOKENS[ era ]
	local function Format( line )
		line = line:gsub( "{(%a+)}", function( key )
			if key == "city" then
				return capital and capital:GetName() or "home"
			end
			return tokens[ key ]
		end )
		if not allowProfanity then
			line = line:gsub( "Piss off", "Get lost" )
			line = line:gsub( "%a+", CLEAN )
		end
		-- capitalise a token that starts the sentence
		return ( line:gsub( "^%l", string.upper ) )
	end

	local start = hash % #lines
	if fits then
		for i = 0, #lines - 1 do
			local line = Format( lines[ ( start + i ) % #lines + 1 ] )
			if fits( line ) then return line end
		end
	end
	return Format( lines[ start + 1 ] )
end

-- Crash guard: a Lua error gives no quote and is logged once
local g_Reported = {}

function UnitVoice.GetQuote( unit, activePlayerID, allowProfanity, fits )
	if not unit or not Players[ activePlayerID ] then return nil end
	local ok, result = pcall( BuildQuote, unit, activePlayerID, allowProfanity, fits )
	if ok then return result end
	local err = tostring( result )
	if not g_Reported[ err ] then
		g_Reported[ err ] = true
		print( "Unit quotes failed:", err )
	end
	return nil
end

-- a fresh start for each game loaded
MapModData.UnitQuotes = nil
StartWatching()