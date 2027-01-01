--==========================================================
-- LeaderComments: short remarks from AI leaders in the diplo ribbon
-- Included by ActionInfoPanel.lua. Local UI only: reads game
-- state, never changes it, no random numbers.
-- Tokens: {us} our leader, {civ} a third civilization, {lux} a luxury
--==========================================================
LeaderComments = {}

local MAX_BUBBLES  = 3   -- most leaders talking at once
local SHOW_SECONDS = 10  -- total time on screen, fades included
local FADE_IN      = 0.8 -- seconds
local FADE_OUT     = 1.2 -- seconds
local IDLE_EVERY   = 4   -- with no news, a leader remarks on relations once in this many turns
local SCROLL_WIDTH = 120 -- CivScrollPanel width in ActionInfoPanel.xml
local COOLDOWN     = 10  -- turns before a leader may repeat a type of remark
local NEAR_UNITS   = 3   -- our military units by their land before they object

--========================= LINES =========================
-- { priority, line, line, ... }  higher priority is shown first
local L = {
	-- something changed between them and us
	warOnUs     = { 100, "Enough talk. Our armies will speak.", "You had this coming, {us}.", "War it is. Say goodbye to your borders.", "My patience has ended. So has your peace.", "Sound the horns. We march on you.", "I tried words. Now I try steel." },
	peaceMade   = {  95, "Let the dead rest. We have peace.", "Peace. Do not make me regret it.", "The guns are quiet. Keep them so.", "Our soldiers may go home at last.", "Enough graves. Let us rebuild.", "Peace, for now. I have a long memory." },
	denouncedUs = {  90, "The world now knows what you are.", "I said it publicly, and I meant it.", "Let every court hear of your conduct.", "I will not pretend any longer.", "Your true face is plain to all.", "Someone had to say it, {us}." },
	weDenounced = {  88, "Your slander will be remembered.", "Brave words, {us}. Costly ones.", "You insult me before the whole world?", "Hypocrisy suits you poorly.", "I will answer that in my own time.", "So that is what you think of me." },
	firstMeet   = {  85, "So, new neighbours. I am watching.", "Greetings, {us}. We have much to discuss.", "A stranger on the horizon. Welcome.", "At last we meet. Tread carefully.", "The world grows smaller today.", "My scouts spoke of you, {us}." },
	friendNew   = {  80, "To our friendship, {us}!", "My people speak well of you today.", "Let this bond outlast us both.", "A friend is worth ten armies.", "Today we stand together.", "I raise my cup to you." },
	friendEnd   = {  78, "Our friendship has run its course.", "I thought we were friends.", "The old promises have gone cold.", "Do not call me friend again.", "So ends a fine chapter.", "We wanted different things, it seems." },
	pactNew     = {  76, "Your enemies are now mine.", "Strike one of us, strike both.", "Our shields are locked together.", "Let our foes count to two.", "Sleep well. My army guards you too.", "One pact, two swords." },
	warmer      = {  50, "Perhaps I misjudged you.", "Your recent conduct pleases me.", "You may be better than your reputation.", "I find my doubts fading.", "Come, sit a little closer to the fire.", "There is hope for us yet." },
	colder      = {  52, "I find myself trusting you less.", "Something about you troubles me lately.", "Your smile no longer convinces me.", "I have been reading troubling reports.", "The air between us has chilled.", "Explain yourself, and soon." },

	-- our wars and denunciations, seen from their side
	foughtFriend = { 74, "{civ} is my friend. Think carefully.", "You attack {civ}? I will not forget.", "Leave {civ} alone. I ask only once.", "Harm {civ} and you wound me too." },
	foughtFoe    = { 70, "War on {civ}? Finally, some good sense.", "Give {civ} my worst regards.", "{civ} had it coming. Strike hard.", "I shall not weep for {civ}." },

	-- things that happened to us
	ourCityLost  = { 60, "I hear you lost a city. Careless.", "Your map looks smaller today.", "One city fewer. Who is next?", "Did you misplace a city, {us}?" },
	ourCityLostF = { 60, "I am sorry about your city, friend.", "Hold fast, {us}. Cities can be retaken.", "A dark day. You are not alone.", "Grieve tonight, rebuild tomorrow." },
	ourCityNew   = { 34, "Another city? You are spreading fast.", "Your borders grow. I have noticed.", "That land could have been useful to me.", "How far do you mean to stretch?" },
	ourCityNewF  = { 34, "A new city! May it prosper.", "Your empire flourishes, friend.", "May its granaries always be full.", "Send word when the first market opens." },
	ourWonder    = { 58, "That wonder should have been mine.", "An impressive monument. Enjoy it.", "All that stone, and for what?", "My builders will hear about this." },
	ourWonderF   = { 58, "Magnificent work! I must visit.", "Your builders are marvels.", "The whole world will travel to see it.", "You have given us all something fine." },
	ourEra       = { 40, "A new age for you. Do not get proud.", "You advance quickly. Curious.", "Who has been teaching your scholars?", "New tools, old habits, I expect." },
	ourGolden    = { 38, "Your golden age will not last forever.", "Such prosperity. It invites envy.", "Gold shines brightest to thieves.", "Enjoy the sunshine while it holds." },
	ourReligion  = { 42, "Keep your prophets out of my cities.", "A new faith? We shall see.", "My people have gods enough.", "Preach at home, {us}." },
	sameIdeology = { 64, "We see the world the same way now.", "You chose wisely. We think alike.", "Welcome to the right side of history.", "Now we have something to build on." },
	otherIdeology= { 64, "Your ideology is a disease.", "We now stand on opposite sides.", "You have chosen badly.", "Our peoples will never agree on this." },
	ourFirst     = { 56, "First in the world? For now.", "Everyone is looking at you, {us}.", "The summit is a lonely place.", "Leaders are there to be overtaken." },

	-- things that happened to them
	theirCityLost = { 62, "I lost a city. Do not gloat.", "A setback. Nothing more.", "What was taken will be taken back.", "Mark this day. I certainly will." },
	theirCityNew  = { 26, "My newest city is a beauty.", "My realm grows. Make room.", "Fresh walls, fresh fields, fresh taxes.", "The settlers have done me proud." },
	theirWonder   = { 44, "Have you seen my new wonder?", "History will remember who built it.", "Come and admire it. Bring coin.", "Now that is how one builds." },
	theirEra      = { 30, "My people enter a new age.", "Try to keep up, {us}.", "The old ways are behind us.", "Our scholars have outdone themselves." },
	theirGolden   = { 28, "These are golden days for us.", "My people have never been happier.", "The treasury sings. So do I.", "Every street is a festival." },
	theirWar      = { 66, "I am at war with {civ}. Stay out of it.", "{civ} will soon learn its lesson.", "My army marches on {civ}.", "Do not trade pity for {civ}." },
	theirPeace    = { 36, "I have made peace with {civ}.", "The business with {civ} is over.", "{civ} and I have put down our swords.", "No more fighting with {civ}, for now." },
	theirFriend   = { 24, "{civ} and I are friends now.", "I have found a friend in {civ}.", "{civ} shows good taste in allies.", "Be kind to {civ}. They are with me." },
	theirDenounce = { 32, "Have you heard about {civ}? Vile.", "Choose: me or {civ}.", "I have told the world about {civ}.", "Never trust a word from {civ}." },

	-- at war with us
	atWarStrong = { 22, "Surrender while you still have cities.", "Your army will not stop mine.", "I have more spears than you have walls.", "This will be over quickly." },
	atWarWeak   = { 22, "We are not finished yet.", "Perhaps... we could talk, {us}?", "A cornered foe bites hardest.", "You will pay for every step." },
	atWar       = { 22, "I will see this war through.", "Your soldiers fight poorly.", "Neither of us sleeps well tonight.", "Let us see who tires first." },

	-- how things stand
	denouncing  = { 20, "I have nothing kind to say to you.", "Do not expect my help.", "I stand by every word I said.", "Take your envoys elsewhere." },
	friend      = { 20, "Good to see you, friend.", "May our peoples prosper together.", "Call on me if you need anything.", "My door is always open to you.", "Dine with me when you next can.", "Few have earned my trust. You have." },
	hostile     = { 20, "Stay away from my borders.", "I do not like you, {us}.", "Your presence sours my morning.", "Speak quickly. I am busy.", "One wrong step is all I need.", "We are not going to be friends." },
	guarded     = { 20, "I have my eye on your armies.", "State your intentions plainly.", "I keep one hand on my sword.", "Trust is earned. Keep earning.", "My sentries report to me hourly.", "What exactly are you planning?" },
	afraid      = { 20, "We want no trouble with you.", "Your strength is... noted.", "Surely there is no need for anger.", "Let us both remain very calm.", "You will find us most reasonable.", "A small gift, perhaps? No?" },
	friendly    = { 20, "A fine day for trade, is it not?", "I think well of you, {us}.", "Your envoys are always welcome.", "We could do great things together.", "Good neighbours make quiet nights.", "I hear pleasant things about you." },
	neutral     = { 20, "Business as usual.", "We shall see what the future brings.", "I have no quarrel with you today.", "Make me an offer worth hearing.", "Neither friend nor foe. Not yet.", "Carry on, and so shall I." },
	pactTalk    = { 20, "Our pact holds. Let them try us.", "My captains have studied your roads.", "Anyone who tests you tests me." },
	sharedEnemy = { 20, "{civ} fights us both. Fools.", "Together we can finish {civ}.", "Do not make peace with {civ} without me." },
	sameIdeologyTalk  = { 20, "Our ideals are winning, friend or not.", "At least you understand how to govern.", "The others will come around to our view." },
	otherIdeologyTalk = { 20, "Your people deserve better ideas.", "How do you govern like that?", "My way will outlast yours." },

	-- gossip to us about a third civ
	praiseCiv = { 20, "{civ} has been good to me.", "You could learn manners from {civ}.", "I hold {civ} in high regard.",
		"A fine people, those of {civ}.", "{civ} keeps its word. Rare these days.", "If you meet {civ}, send my regards." },
	grumbleCiv = { 20, "{civ} is getting above itself.", "I would not turn my back on {civ}.", "{civ} talks much and delivers little.",
		"Have you noticed how {civ} boasts?", "Something about {civ} bothers me.", "Keep an eye on {civ}. I do." },
	insultCiv = { 20, "{civ}? Goats with a flag.", "I have met wiser turnips than {civ}.", "{civ} could not govern a fish stall.",
		"The envoys of {civ} smell of cheese.", "{civ}'s army? I have seen scarier ducks.", "All {civ} builds is excuses." },

	-- nuclear strikes
	nukeMine  = { 98, "I did what had to be done.", "Now you know what I am willing to do.", "Do not ask me to be proud of it.", "Let that light be a warning." },
	nukeUs    = { 97, "You used THAT weapon? Monster.", "There are lines one does not cross.", "The sky burned because of you, {us}.", "History will not forgive this." },
	nukeOther = { 96, "{civ} has unleashed the atom. Madness.", "Did you see what {civ} did?", "{civ} has poisoned the earth itself.", "After {civ}'s bomb, who is safe?" },

	-- our units in or beside their territory
	nearBorder  = { 63, "Your soldiers seem lost. Shall I point?", "Why are your troops at my door?", "That is a lot of you near my land.",
		"Move your army, {us}. Now would be good.", "My sentries are counting your spears." },
	nearBorderF = { 63, "Your troops are close. All is well, yes?", "Visiting with an army, friend?", "Your soldiers may admire. Not linger.",
		"My farmers are waving at your soldiers." },

	-- their treasury is running dry
	broke = { 46, "The vaults echo. Do not ask.", "My treasurer has stopped smiling.", "Gold is... temporarily elsewhere.",
		"Could you lend a friend a few coins?", "I have more bills than soldiers." },

	-- our trade routes to their cities
	tradeNew     = { 48, "Your merchants are welcome here.", "A new caravan! What have you brought?", "Trade suits us both, {us}.", "My markets thank you." },
	tradeNewH    = { 48, "Your traders are here. I count spoons.", "Sell your wares and go.", "Your merchants talk too much.", "Commerce, yes. Friendship, no." },
	tradeTalk    = { 20, "Your traders are becoming regulars.", "The road between us is busy.", "Keep the caravans coming." },
	tradeTalkH   = { 20, "I tax your merchants with pleasure.", "Your caravans track mud everywhere.", "Do not think trade buys my favour." },

	-- military balance
	strongHostile  = { 20, "My parade alone outnumbers your army.", "Your army is rather small. Curious.", "Who guards your cities, {us}?", "Be polite. I can afford not to be." },
	strongFriendly = { 20, "Your army is thin. Shall I watch over you?", "Train more soldiers, friend. Please.", "If trouble comes, send word to me." },
	strongNeutral  = { 20, "My generals are getting restless.", "You might want a few more walls.", "We have soldiers to spare. You do not." },
	weakHostile    = { 20, "Big armies make clumsy masters.", "All those soldiers, and no manners.", "Do not think numbers frighten us." },
	weakFriendly   = { 20, "What an army! I am glad we are friends.", "Your soldiers look splendid.", "With you nearby, I sleep soundly." },
	weakNeutral    = { 20, "That is a great many spears you have.", "Who is all that army for?", "Keep your legions pointed elsewhere." },
	evenArmy       = { 20, "Our armies are well matched.", "Neither of us would enjoy that war.", "Your generals and mine could talk shop." },

	-- standing
	theyLead = { 20, "The view from the top is lovely.", "You are falling behind, {us}.", "Study my cities. You may learn." },
	weLead   = { 20, "You are doing rather too well.", "Enjoy your lead while you have it.", "Everyone is taking notes on you." },

	-- luxuries
	offerLux = { 20, "I have spare {lux}. Shall we trade?", "Your people lack {lux}. Mine do not.", "Interested in some {lux}?", "My {lux} could brighten your cities." },
	wantLux  = { 20, "Could you spare some {lux}?", "My people long for your {lux}.", "Name your price for {lux}.", "You have {lux} to spare, I hear." },
	hoardLux = { 20, "I have {lux} to spare. Not for you.", "No {lux} for your people? Pity.", "Admire my {lux} from afar." },

	-- their people are unhappy and we have a luxury they lack
	buyLux = { 55, "My people grumble. Sell me your {lux}?", "I will pay well for {lux}. And soon.", "The streets are restless. I need {lux}.",
		"{lux} would calm my cities. Your price?", "My court is sour. Could {lux} be bought?", "Gold for your {lux}? My people insist." },

	-- a war they might join us in
	warTogether = { 54, "{civ} grows bold. Shall we strike together?", "You and I against {civ}. Think on it.", "I would march on {civ}, if you would too.",
		"{civ} troubles us both. Let us end it.", "Name the day, and we both fall on {civ}." },
	joinOurWar  = { 54, "Need help with {civ}? My army is ready.", "I would join your war on {civ}. Just ask.", "Say the word and {civ} fights us both.",
		"Why fight {civ} alone? Invite me." },
}

-- by the leader's own era (0 = Ancient ... 7 = Information)
local ERA = {
	[0] = { peace = { "The fire is warm and the grain is stored.", "Have you tried this wheel thing?", "The stars seem to be telling us something.", "Bronze! It is all anyone talks of." },
	        war = { "Sharpen the spears.", "Our slingers are eager." } },
	[1] = { peace = { "Our philosophers argue from dawn to dusk.", "Good roads make a good realm.", "The marble arrives next week.", "Have you read our newest scrolls?" },
	        war = { "The phalanx does not yield.", "Iron will settle this." } },
	[2] = { peace = { "The guilds want a word with me. Again.", "Our cathedral is nearly half done.", "A knight costs more than a village.", "The harvest fair begins tomorrow." },
	        war = { "Man the battlements!", "My knights are saddled." } },
	[3] = { peace = { "My painters are very expensive.", "We have printed a pamphlet about you.", "The new maps show such wide oceans.", "Come, hear our finest composer." },
	        war = { "Roll out the cannon.", "Powder changes everything." } },
	[4] = { peace = { "The factories never sleep. Nor do I.", "Smoke means progress, they tell me.", "The railway runs almost on time.", "Coal is on everyone's mind." },
	        war = { "The trains carry my troops to you.", "Fix bayonets." } },
	[5] = { peace = { "Have you heard the wireless tonight?", "Aeroplanes! Whatever next?", "My people queue for the cinema.", "Oil makes fools of us all." },
	        war = { "My bombers have their maps.", "The factories now build tanks." } },
	[6] = { peace = { "Let us keep the missiles in their silos.", "Television has made my people restless.", "We have begun looking at the moon.", "Computers fill whole rooms now." },
	        war = { "Do not make me reach for worse weapons.", "Jets will darken your skies." } },
	[7] = { peace = { "My advisors now send me messages all day.", "Everyone is online. Nobody is listening.", "The stars are within reach.", "Our satellites send their regards." },
	        war = { "We see your every move from orbit.", "Your networks will go dark." } },
}

-- by civilization: n = neutral, f = friendly, h = hostile, w = at war with us
-- (s = sayings, added from the table below)
local CIV = {
	AMERICA   = { n={"A frontier is a promise to my people.","Liberty travels well. So does commerce."}, f={"Partners like you are good for business.","Let freedom ring in both our lands."}, h={"Do not test our resolve.","We have dealt with bullies before."}, w={"We did not start this to lose it.","Every town will send volunteers."} },
	ARABIA    = { n={"The caravans bring news and spice.","The desert teaches patience."}, f={"My tent is yours, and my coffee.","May our caravans never be strangers."}, h={"The sands swallow the careless.","Your merchants may find the road long."}, w={"My riders come with the dawn wind.","The desert will not shelter you."} },
	ASSYRIA   = { n={"Nineveh's library has room for your tales.","A wise king collects tablets."}, f={"Your name is carved beside mine.","Borrow a tablet. Do return it."}, h={"My siege towers are very patient.","Your walls look thin from here."}, w={"No gate has held us for long.","The rams are already rolling."} },
	AUSTRIA   = { n={"Vienna is lovely this season.","A good marriage can outdo an army."}, f={"You must join us for the next waltz.","Coffee and cake, my dear friend?"}, h={"You are no longer on the guest list.","Such dreadful manners."}, w={"The orchestra stops. The drums begin.","Vienna has outlasted worse than you."} },
	AZTEC     = { n={"The floating gardens bloom.","The sun rises on a proud people."}, f={"Share our chocolate, honoured friend.","The jaguar walks beside you today."}, h={"The jaguar is watching you.","Our warriors grow restless."}, w={"The jaguar warriors have your scent.","The drums sound from the great temple."} },
	BABYLON   = { n={"The gardens need watering again.","Our astronomers rarely sleep."}, f={"Walk with me in the hanging gardens.","The stars favour our friendship."}, h={"Our walls are tall. Our memory longer.","The stars do not favour you."}, w={"The Ishtar Gate will not open to you.","It is written: you will fail."} },
	BRAZIL    = { n={"The festival is only weeks away.","The forest keeps its own counsel."}, f={"Come to carnival, my friend!","Dance with us tonight."}, h={"You are spoiling the music.","No carnival invitation for you."}, w={"The jungle fights on our side.","You have silenced the drums. Big mistake."} },
	BYZANTIUM = { n={"The court has its intrigues, as ever.","Purple is a difficult colour to keep."}, f={"You are welcome beneath our great dome.","Let us light candles for our alliance."}, h={"I have seen subtler schemes than yours.","The harbour chain is raised to you."}, w={"Our walls have humbled many.","Greek fire waits on the water."} },
	CARTHAGE  = { n={"The harbour is full of sails.","Every coast has a price."}, f={"Our fleet will carry your goods gladly.","Profit shared is friendship doubled."}, h={"Mind your ships.","Even mountains will not stop us."}, w={"We have elephants and no patience.","Your coasts belong to my fleet."} },
	CELTS     = { n={"The old woods whisper tonight.","Our bards need fresh material."}, f={"The bards will sing of you, friend.","Pull up a bench by our hearth."}, h={"The bards have a rude song about you.","Stay out of our forests."}, w={"Paint your faces. We go to war.","The woods will close behind you."} },
	CHINA     = { n={"Order at home brings peace abroad.","The scholars sit their examinations."}, f={"Harmony between us serves all.","Take tea with me, honoured friend."}, h={"A small stone can be stepped over.","Your conduct lacks all propriety."}, w={"The crossbows are without number.","The long wall stands. Will you?"} },
	DENMARK   = { n={"The longships are freshly tarred.","A fair wind is better than gold."}, f={"There is mead in the hall for you.","Sail with us, friend."}, h={"Lock up your silver.","Nice coastline. Easy landing."}, w={"The longships have left harbour.","We come from the sea."} },
	EGYPT     = { n={"The river rose well this year.","Stone remembers what people forget."}, f={"May the river bless your fields too.","I shall carve your name kindly."}, h={"Your monuments will be sand. Mine, stone.","Do not disturb my peace."}, w={"My chariots raise the dust.","No tomb awaits you here."} },
	ENGLAND   = { n={"Dreadful weather. Splendid for ships.","Tea first, diplomacy after."}, f={"Do come round for tea.","Jolly good to have you with us."}, h={"How very disappointing of you.","The fleet is exercising near you."}, w={"The longbows are strung.","You will find the Channel rather busy."} },
	ETHIOPIA  = { n={"The highlands are calm.","Our churches are cut from living rock."}, f={"Share our coffee, dear friend.","The mountains welcome you."}, h={"The highlands have never welcomed bullies.","Climb no further."}, w={"Every mountain is a fortress.","We defend our home to the last."} },
	FRANCE    = { n={"The salons are buzzing with gossip.","Culture is the finest conquest."}, f={"A toast, my dear friend!","Paris will receive you warmly."}, h={"Your taste is as poor as your manners.","I find you terribly dull."}, w={"The columns are formed.","To arms! Glory awaits."} },
	GERMANY   = { n={"The workshops are running to schedule.","Order makes all things possible."}, f={"Our engineers would gladly help yours.","A reliable friend. Excellent."}, h={"I have plans drawn up for you.","Your disorder offends me."}, w={"Mobilisation is complete.","The timetable has you defeated by spring."} },
	GREECE    = { n={"The assembly has talked all day.","Even the gods enjoy a good debate."}, f={"Come, recline and share our olives.","We shall compete only in games."}, h={"Pride goes before a very long fall.","The oracle had rude words for you."}, w={"Lock shields!","Our hoplites hold the pass."} },
	HUNS      = { n={"A saddle is the only throne I need.","The grass is good. We may move."}, f={"Ride with us, friend.","There is always meat at my fire."}, h={"Your fields would suit my horses.","Walls are only an invitation."}, w={"You will hear the hooves at night.","Ride them down."} },
	INCA      = { n={"The terraces are green to the clouds.","The runners bring word from the peaks."}, f={"Our mountain roads are open to you.","The sun smiles on us both."}, h={"You will not climb to us.","The mountains do not move for you."}, w={"Stones will rain from the heights.","The peaks are ours."} },
	INDIA     = { n={"The monsoon arrives when it pleases.","A great land holds many voices."}, f={"Come, be our guest for the festival.","May peace dwell between our houses."}, h={"Anger is a poor adviser, even yours.","We will not be pushed."}, w={"The elephants are armoured.","You have disturbed a long peace."} },
	INDONESIA = { n={"A thousand islands, a thousand markets.","The spice winds are blowing."}, f={"Our harbours smell of clove for you.","Island to island, we are friends."}, h={"The straits may close to you.","Sail elsewhere."}, w={"Every island hides a fleet.","The sea is our wall."} },
	IROQUOIS  = { n={"The council fire burns low and steady.","The forest provides for the patient."}, f={"Sit at our council fire.","Let the great tree of peace shade us."}, h={"The forest sees your every step.","The council speaks poorly of you."}, w={"The council has decided. War.","You will be lost among our trees."} },
	JAPAN     = { n={"The blossoms will not wait for anyone.","Discipline is a quiet art."}, f={"View the blossoms with us, friend.","Your honour does you credit."}, h={"You have forgotten your manners.","My blade is freshly polished."}, w={"We will not bend.","The samurai await your advance."} },
	KOREA     = { n={"Our scholars have built a better clock.","Study is the root of strength."}, f={"Our academies are open to yours.","Knowledge shared grows twice as fast."}, h={"You would do well to read more.","Our turtle ships are waiting."}, w={"Iron ships will meet your fleet.","The rocket carts are loaded."} },
	MAYA      = { n={"The calendar turns as it should.","The observatory saw a fine eclipse."}, f={"The calendar marks today as lucky.","Come taste our cacao."}, h={"I have circled a bad day for you.","The heavens frown at you."}, w={"The count of your days is short.","The atlatls are ready."} },
	MONGOL    = { n={"The horizon is never far enough.","A good horse is worth a palace."}, f={"My riders will guard your roads.","Share the felt tent, friend."}, h={"Your land looks like good pasture.","Pay respect while it is still cheap."}, w={"The horde does not tire.","Arrows first. Questions never."} },
	MOROCCO   = { n={"The market in the square never closes.","Caravans cross the mountains today."}, f={"Mint tea for my honoured friend.","Our souks offer you the best price."}, h={"Your caravans are not welcome.","The price for you has doubled."}, w={"The desert riders are loose.","You will thirst out there."} },
	NETHERLANDS = { n={"The tulips are fetching silly prices.","We build land where there was sea."}, f={"A fair deal between fair friends.","Our warehouses are open to you."}, h={"You are a poor credit risk.","We can flood the road to our door."}, w={"Open the dykes if we must.","The Sea Beggars sail again."} },
	OTTOMAN   = { n={"The straits are crowded with trade.","A great court needs great architects."}, f={"Come, there is coffee and music.","Our fleet salutes you."}, h={"The toll for you has gone up.","My cannon are very large."}, w={"The janissaries march.","No wall withstands our guns."} },
	PERSIA    = { n={"A garden is a kingdom in small.","The royal road is swept and open."}, f={"Walk in my garden, friend.","Gifts for you travel the royal road."}, h={"Even my patience has borders.","Kneel or keep your distance."}, w={"The Immortals advance.","We are more than you can count."} },
	POLAND    = { n={"The fields are golden to the horizon.","The parliament argues, as is healthy."}, f={"A guest in the house is a blessing.","Our riders are at your side."}, h={"Do not mistake our plains for an opening.","We have long memories here."}, w={"The winged riders are charging.","We will hold, as we always have."} },
	POLYNESIA = { n={"The stars will guide the canoes home.","There is always another island."}, f={"Our canoes bring you gifts.","The same ocean holds us both."}, h={"These waters are not yours.","The tide is turning against you."}, w={"The war canoes are launched.","We strike from beyond the horizon."} },
	PORTUGAL  = { n={"Another ship home, heavy with spice.","The charts grow with every voyage."}, f={"My navigators will share a chart or two.","A fair wind to you, friend."}, h={"Your ports are on our list.","We can trade around you."}, w={"The caravels open their gunports.","The seas are closed to you."} },
	ROME      = { n={"All roads need repair eventually.","The senate is in one of its moods."}, f={"Rome is glad to call you ally.","Come to the games as my guest."}, h={"Rome does not forget an insult.","You would make a tidy province."}, w={"The legions are on the road.","We build roads straight to your gates."} },
	RUSSIA    = { n={"The winter is coming along nicely.","The land is wide. So is our patience."}, f={"Warm yourself by our stove, friend.","Bread and salt for an honoured guest."}, h={"You would not enjoy our winters.","Do not poke the bear."}, w={"The snow is our oldest general.","You will march far and find little."} },
	SHOSHONE  = { n={"The land speaks to those who listen.","The herds are moving north."}, f={"Hunt beside us, friend.","This valley has room for a guest."}, h={"This land is spoken for.","Step back from our hunting grounds."}, w={"We know every ridge and river.","You fight on our ground now."} },
	SIAM      = { n={"The temple bells ring sweetly.","The white elephant is in good health."}, f={"Our gates open wide for you.","May good fortune follow you home."}, h={"A polite warning: do not.","Your rudeness has been recorded."}, w={"The war elephants trumpet.","We have never been easy prey."} },
	SONGHAI   = { n={"The great river carries our gold.","Timbuktu's scholars are at their books."}, f={"Salt and gold for a good friend.","Our libraries welcome your scholars."}, h={"My river guard has noticed you.","You cannot afford to anger me."}, w={"The river fleet moves by night.","My cavalry will find you."} },
	SPAIN     = { n={"A new chart has arrived from the west.","There are wonders yet undiscovered."}, f={"My house is your house.","We shall explore the world together."}, h={"You stand between me and my gold.","I do not care for your tone."}, w={"The tercios are formed.","The armada has sailed."} },
	SWEDEN    = { n={"The prizes are awarded this season.","The northern lights were splendid."}, f={"A gift for my good friend.","Your people would like our midsummer."}, h={"No prize for you this year.","The north has sharp edges."}, w={"The lion of the north wakes.","Our guns move faster than you think."} },
	VENICE    = { n={"One fine city is quite enough.","The canals smell of money."}, f={"For you, a very special price.","Take a gondola as my guest."}, h={"Your credit is no good here.","I can buy better friends than you."}, w={"I can hire armies by the dozen.","The arsenal builds a ship a day."} },
	ZULU      = { n={"The cattle are fat and the young train.","A short spear asks for courage."}, f={"There is a feast, and a place for you.","Your enemies will think twice."}, h={"My regiments run farther than you think.","Lower your eyes."}, w={"The horns of the army close around you.","The shields are drumming."} },
}

-- each civilization's own sayings, used when not at war with us
local SAYINGS = {
	AMERICA     = { "Early to bed, early to rise.", "E pluribus unum: out of many, one." },
	ARABIA      = { "Trust in God, but tie your camel.", "Choose the neighbour before the house." },
	ASSYRIA     = { "A lion does not ask the goat's leave.", "What is pressed in clay outlives kings." },
	AUSTRIA     = { "Let others wage war. We arrange weddings.", "Hopeless, perhaps, but not serious." },
	AZTEC       = { "Flower and song: that is what endures.", "The earth is slippery. Walk with care." },
	BABYLON     = { "Let the strong not oppress the weak.", "First the omen, then the journey." },
	BRAZIL      = { "Grain by grain, the hen fills her belly.", "Soft water on hard stone wears it through." },
	BYZANTIUM   = { "A kind word in court, a dagger noted.", "The city is guarded by God, and by walls." },
	CARTHAGE    = { "A wise merchant never shows all his wares.", "The sea rewards those who dare it." },
	CELTS       = { "There is no hearth like your own hearth.", "Strength lies in sticking together." },
	CHINA       = { "A thousand-mile road starts with one step.", "Is it not a joy to greet friends from afar?" },
	DENMARK     = { "Cattle die, kin die, good fame lives on.", "One should be wary on unknown roads." },
	EGYPT       = { "May your heart be light as a feather.", "Speak truth, do justice." },
	ENGLAND     = { "Fine words butter no parsnips.", "Make hay while the sun shines." },
	ETHIOPIA    = { "When spider webs unite, they bind a lion.", "Little by little the egg learns to walk." },
	FRANCE      = { "Little by little, the bird builds its nest.", "Impossible is not French." },
	GERMANY     = { "The morning hour has gold in its mouth.", "Trust is good. Control is better." },
	GREECE      = { "Know thyself.", "Nothing in excess." },
	HUNS        = { "A man on foot is only half a man.", "The bow is strung before the greeting." },
	INCA        = { "Do not steal, do not lie, do not be idle.", "Today you help me, tomorrow I help you." },
	INDIA       = { "Truth alone triumphs.", "The world is one family." },
	INDONESIA   = { "Unity in diversity.", "Little by little, it becomes a hill." },
	IROQUOIS    = { "Think of the seventh generation.", "One arrow snaps. A bundle holds." },
	JAPAN       = { "Fall seven times, rise eight.", "The nail that sticks out is hammered down." },
	KOREA       = { "Gather dust and you build a mountain.", "Even a sheet of paper is lighter shared." },
	MAYA        = { "From maize we were made.", "Each day carries its own burden." },
	MONGOL      = { "A man's word is harder than stone.", "While you live, see the world." },
	MOROCCO     = { "A guest for a day, a friend for a life.", "Haste is a thief of good bargains." },
	NETHERLANDS = { "Act normal. That is mad enough.", "Who does not respect the penny loses it." },
	OTTOMAN     = { "A cup of coffee is remembered forty years.", "A sweet tongue coaxes the snake out." },
	PERSIA      = { "This too shall pass.", "The sons of Adam are limbs of one body." },
	POLAND      = { "A guest in the home is God in the home.", "Not my circus, not my monkeys." },
	POLYNESIA   = { "The canoe goes far when all paddle.", "Look to the stars before the sails." },
	PORTUGAL    = { "To sail is necessary.", "Who does not risk does not nibble." },
	ROME        = { "Fortune favours the bold.", "If you want peace, prepare for war." },
	RUSSIA      = { "Trust, but verify.", "Measure seven times, cut once." },
	SHOSHONE    = { "The land was here before our names.", "Take what you need. Leave the rest." },
	SIAM        = { "When the water rises, hurry to draw it.", "Going slowly, one gets a fine knife." },
	SONGHAI     = { "Salt from the north, gold from the south.", "No river swells with clear water alone." },
	SPAIN       = { "Tell me your company, I will tell who you are.", "A closed mouth catches no flies." },
	SWEDEN      = { "Just enough is best.", "Shared joy is double joy." },
	VENICE      = { "Venetians first, Christians after.", "A good ledger never forgets." },
	ZULU        = { "A person is a person through other people.", "No sun sets without its histories." },
}
for kind, lines in pairs( SAYINGS ) do CIV[ kind ].s = lines end

--========================= STATE =========================
local Players, Teams, Game, GameDefines = Players, Teams, Game, GameDefines
local Locale, ContextPtr, Controls, Events = Locale, ContextPtr, Controls, Events
local GameInfo, ResourceUsageTypes = GameInfo, ResourceUsageTypes
local Map, DomainTypes, DirectionTypes = Map, DomainTypes, DirectionTypes
local GameEvents = GameEvents

local APPROACH = MajorCivApproachTypes
local MOOD, RANK = {}, {}
for _, m in ipairs{ { "WAR", "hostile", 1 }, { "HOSTILE", "hostile", 1 }, { "GUARDED", "guarded", 2 },
		{ "AFRAID", "afraid" }, { "NEUTRAL", "neutral", 3 }, { "FRIENDLY", "friendly", 4 } } do
	local id = APPROACH[ "MAJOR_CIV_APPROACH_" .. m[1] ]
	if id then MOOD[ id ], RANK[ id ] = m[2], m[3] end
end

local g_rows             -- playerID -> ribbon instance
local g_strikes = {}     -- attacker's playerID for each nuclear detonation, oldest first
local g_memory = {}      -- viewer playerID -> last snapshot
local g_shown = {}       -- bubbles currently open
local g_age = 0          -- seconds the open bubbles have been showing
local g_history = {}     -- viewer -> leader -> remark type -> { turn, count }
local g_luxuries         -- list of { id, name }, filled on first use

--======================= SNAPSHOT ========================
-- Calls a method only if this game version has it
local function Get( object, method, default )
	local f = object[ method ]
	if f then return f( object ) end
	return default
end

-- How many of our military units are in, or next to, each player's land
local function UnitsNear( viewer )
	local near = {}
	for unit in viewer:Units() do
		local plot = unit:GetPlot()
		-- garrisons and aircraft are not massing on anyone's border
		if plot and unit:IsCombatUnit() and unit:GetDomainType() ~= DomainTypes.DOMAIN_AIR and not plot:IsCity() then
			local owners = { [ plot:GetOwner() ] = true }
			for direction = 0, DirectionTypes.NUM_DIRECTION_TYPES - 1 do
				local beside = Map.PlotDirection( plot:GetX(), plot:GetY(), direction )
				if beside then owners[ beside:GetOwner() ] = true end
			end
			for owner in pairs( owners ) do near[ owner ] = ( near[ owner ] or 0 ) + 1 end
		end
	end
	return near
end

local function Facts( player )
	return {
		broke    = player:GetGold() < 100 and player:CalculateGoldRate() < 0,
		cities   = player:GetNumCities(),
		era      = player:GetCurrentEra(),
		golden   = player:IsGoldenAge(),
		wonders  = Get( player, "GetNumWorldWonders", 0 ),
		religion = Get( player, "HasCreatedReligion", false ),
		ideology = Get( player, "GetLateGamePolicyTree", -1 ),
		score    = player:GetScore(),
		happiness = Get( player, "GetExcessHappiness", 0 ),
	}
end

local function TakeSnapshot( viewerID )
	local viewer = Players[ viewerID ]
	local team = Teams[ viewer:GetTeam() ]
	local snap = { turn = Game.GetGameTurn(), us = Facts( viewer ), civs = {}, ids = {}, first = true }

	snap.strikes = #g_strikes -- nukes seen so far
	local near = UnitsNear( viewer )
	-- trade routes only exist in Brave New World
	local routes = {}
	for _, route in ipairs( Get( viewer, "GetTradeRoutes", {} ) ) do
		routes[ route.ToID ] = ( routes[ route.ToID ] or 0 ) + 1
	end

	for id = 0, GameDefines.MAX_MAJOR_CIVS - 1 do
		local p = Players[ id ]
		if id ~= viewerID and p and p:IsAlive() and team:IsHasMet( p:GetTeam() ) then
			local theirTeam = Teams[ p:GetTeam() ]
			local c = Facts( p )
			c.human    = p:IsHuman()
			c.nearby   = near[ id ] or 0
			c.routes   = routes[ id ] or 0
			local info = GameInfo.Civilizations[ p:GetCivilizationType() ]
			c.kind     = info and info.Type:gsub( "^CIVILIZATION_", "" )
			c.war      = team:IsAtWar( p:GetTeam() )
			c.friend   = p:IsDoF( viewerID )
			c.denounce = p:IsDenouncingPlayer( viewerID )
			c.weDenounce = viewer:IsDenouncingPlayer( id )
			c.pact     = theirTeam:IsDefensivePact( viewer:GetTeam() )
			c.approach = not c.human and viewer:GetApproachTowardsUsGuess( id ) or -1
			c.might    = p:GetMilitaryMight()
			c.wars, c.friends, c.denounces = {}, {}, {}
			snap.civs[ id ] = c
			snap.ids[ #snap.ids + 1 ] = id
			if c.score > snap.us.score then snap.first = false end
		end
	end

	-- relations between the civs we know
	for _, a in ipairs( snap.ids ) do
		local p = Players[ a ]
		local theirTeam = Teams[ p:GetTeam() ]
		local c = snap.civs[ a ]
		for _, b in ipairs( snap.ids ) do
			if a ~= b then
				if theirTeam:IsAtWar( Players[ b ]:GetTeam() ) then c.wars[ b ] = true end
				if p:IsDoF( b ) then c.friends[ b ] = true end
				if p:IsDenouncingPlayer( b ) then c.denounces[ b ] = true end
			end
		end
	end
	snap.might = viewer:GetMilitaryMight()
	return snap
end

--======================= LUXURIES ========================
local function Luxuries()
	if not g_luxuries then
		g_luxuries = {}
		for r in GameInfo.Resources() do
			if Game.GetResourceUsageType( r.ID ) == ResourceUsageTypes.RESOURCEUSAGE_LUXURY then
				g_luxuries[ #g_luxuries + 1 ] = { id = r.ID, name = r.Description }
			end
		end
	end
	return g_luxuries
end

-- Name of a luxury the giver has a spare copy of and the taker lacks
local function SpareFor( giver, taker, turn )
	local found = {}
	for _, r in ipairs( Luxuries() ) do
		if giver:GetNumResourceAvailable( r.id, false ) >= 2 and taker:GetNumResourceAvailable( r.id, true ) <= 0 then
			found[ #found + 1 ] = r.name
		end
	end
	if #found > 0 then
		return Locale.ConvertTextKey( found[ 1 + math.floor( turn / IDLE_EVERY ) % #found ] )
	end
end

--======================= JOINT WAR =======================
-- A third civ this leader would plausibly fight alongside us. This is an
-- estimate from visible relations: the game does not tell Lua what the AI
-- would actually answer.
local function WarPartner( id, new )
	local c = new.civs[ id ]
	local mood = MOOD[ c.approach ] or "neutral"
	-- not with an enemy of ours, or from a very unhappy empire
	if c.war or c.denounce or c.weDenounce or mood == "hostile" or mood == "afraid" or c.happiness <= -10 then return end
	local close = c.friend or c.pact or mood == "friendly"
	local ourTeam = Players[ new.viewerID ]:GetTeam()
	local theirTeam = Players[ id ]:GetTeam()

	for _, b in ipairs( new.ids ) do
		local t = new.civs[ b ]
		local team = Players[ b ]:GetTeam()
		if b ~= id and team ~= ourTeam and team ~= theirTeam
			-- nobody's friend or ally on our side
			and not t.friend and not t.pact and not c.friends[ b ] and not c.wars[ b ]
			and not Teams[ theirTeam ]:IsDefensivePact( team )
			-- a close partner who dislikes them, or a shared public grudge
			and ( ( close and ( c.denounces[ b ] or t.war ) ) or ( c.denounces[ b ] and t.weDenounce ) )
			-- not hopelessly outmatched
			and c.might >= t.might * 0.6
			and Teams[ theirTeam ]:CanDeclareWar( team )
			and ( t.war or Teams[ ourTeam ]:CanDeclareWar( team ) ) then
			return b, t.war and "joinOurWar" or "warTogether"
		end
	end
end

--===================== CHOOSING LINES ====================
-- The lines available to this leader for a type of remark
local function Pool( tag, c )
	if tag == "eraPeace" or tag == "eraWar" then
		local e = ERA[ c.era ]
		return e and e[ tag == "eraWar" and "war" or "peace" ] or {}
	end
	local key = tag:match( "^civ_(%a)$" )
	if key then
		return CIV[ c.kind ] and CIV[ c.kind ][ key ] or {}
	end
	local lines = {}
	for i = 2, #L[ tag ] do lines[ #lines + 1 ] = L[ tag ][ i ] end
	return lines
end

-- Things worth saying when there is no news
local function IdleTopics( id, new )
	local c, us = new.civs[ id ], new.us
	local topics = {}
	local function Add( tag, civ, lux ) topics[ #topics + 1 ] = { tag = tag, civ = civ, lux = lux } end

	if c.war then
		Add( c.might > new.might * 1.5 and "atWarStrong" or new.might > c.might * 1.5 and "atWarWeak" or "atWar" )
		Add( "civ_w" )
		Add( "eraWar" )
		return topics
	end

	local mood = MOOD[ c.approach ] or "neutral"
	local tone = "neutral"
	if c.denounce or mood == "hostile" or mood == "guarded" then tone = "hostile"
	elseif c.friend or c.pact or mood == "friendly" then tone = "friendly" end

	Add( c.denounce and "denouncing" or c.friend and "friend" or mood )
	Add( "civ_" .. tone:sub( 1, 1 ) )
	Add( "civ_s" )
	Add( "eraPeace" )

	local suffix = tone:sub( 1, 1 ):upper() .. tone:sub( 2 )
	if c.might > new.might * 2 then Add( "strong" .. suffix )
	elseif new.might > c.might * 2 then Add( "weak" .. suffix )
	elseif c.might > new.might * 0.8 and new.might > c.might * 0.8 then Add( "evenArmy" )
	end

	local them, viewer = Players[ id ], Players[ new.viewerID ]
	local lux = SpareFor( them, viewer, new.turn )
	if lux then Add( tone == "hostile" and "hoardLux" or "offerLux", nil, lux ) end
	if tone ~= "hostile" then
		lux = SpareFor( viewer, them, new.turn )
		if lux then Add( "wantLux", nil, lux ) end
	end

	-- one third civ at a time, a different one as the turns pass
	local gossip = {}
	for _, b in ipairs( new.ids ) do
		local t = new.civs[ b ]
		if b ~= id then
			if c.wars[ b ] or c.denounces[ b ] then gossip[ #gossip + 1 ] = { "insultCiv", b }
			elseif c.friends[ b ] then
				if not t.war then gossip[ #gossip + 1 ] = { "praiseCiv", b } end
			elseif t.denounces[ id ] or t.score > c.score * 1.2 then gossip[ #gossip + 1 ] = { "grumbleCiv", b }
			end
		end
	end
	if #gossip > 0 then
		local g = gossip[ 1 + ( math.floor( new.turn / IDLE_EVERY ) + id ) % #gossip ]
		Add( g[ 1 ], g[ 2 ] )
	end

	if c.routes > 0 then Add( tone == "hostile" and "tradeTalkH" or "tradeTalk" ) end
	if c.pact then Add( "pactTalk" ) end
	for _, b in ipairs( new.ids ) do
		if c.wars[ b ] and new.civs[ b ].war then Add( "sharedEnemy", b ) break end
	end
	if us.ideology >= 0 and c.ideology >= 0 then
		Add( us.ideology == c.ideology and "sameIdeologyTalk" or "otherIdeologyTalk" )
	end
	if c.score > us.score * 1.2 then Add( "theyLead" )
	elseif us.score > c.score * 1.2 then Add( "weLead" )
	end
	return topics
end

-- First civ (in ID order) present now that was not there before
local function NewKey( ids, now, before )
	for _, id in ipairs( ids ) do
		if now[ id ] and not before[ id ] then return id end
	end
end

-- Everything this leader could say this turn, most important first
local function Pick( id, new, old )
	local c, us = new.civs[ id ], new.us
	local offers = {}
	local function Offer( tag, civ, lux )
		offers[ #offers + 1 ] = { tag = tag, priority = L[ tag ][ 1 ], civ = civ, lux = lux }
	end

	-- standing wishes: these need no change since last turn
	if not c.war then
		local mood = MOOD[ c.approach ] or "neutral"
		if c.nearby >= NEAR_UNITS then Offer( ( c.friend or c.pact ) and "nearBorderF" or "nearBorder" ) end
		if c.broke and not c.denounce and mood ~= "hostile" then Offer( "broke" ) end
		if c.happiness < 0 and not c.broke and not c.denounce and mood ~= "hostile" then
			local lux = SpareFor( Players[ new.viewerID ], Players[ id ], new.turn )
			if lux then Offer( "buyLux", nil, lux ) end
		end
		local b, tag = WarPartner( id, new )
		if b then Offer( tag, b ) end
	end

	local o = old and old.civs[ id ]
	if old and not o then Offer( "firstMeet" ) end
	if o then
		local was = old.us
		if c.war and not o.war then Offer( "warOnUs" ) end
		if o.war and not c.war then Offer( "peaceMade" ) end
		if c.denounce and not o.denounce then Offer( "denouncedUs" ) end
		if c.weDenounce and not o.weDenounce then Offer( "weDenounced" ) end
		if c.friend and not o.friend then Offer( "friendNew" ) end
		if o.friend and not c.friend then Offer( "friendEnd" ) end
		if c.pact and not o.pact then Offer( "pactNew" ) end
		local r, r0 = RANK[ c.approach ], RANK[ o.approach ]
		if r and r0 and not c.war and not o.war then
			if r > r0 then Offer( "warmer" ) elseif r < r0 then Offer( "colder" ) end
		end

		if c.routes > o.routes and not c.war then
			local mood = MOOD[ c.approach ] or "neutral"
			Offer( ( c.denounce or mood == "hostile" or mood == "guarded" ) and "tradeNewH" or "tradeNew" )
		end

		-- nukes set off since we last looked
		for i = old.strikes + 1, new.strikes do
			local attacker = g_strikes[ i ]
			if attacker == id then Offer( "nukeMine" )
			elseif attacker == new.viewerID then Offer( "nukeUs" )
			elseif new.civs[ attacker ] then Offer( "nukeOther", attacker )
			end
		end

		-- wars we have just entered with someone else
		if not c.war then
			for _, b in ipairs( new.ids ) do
				local other, before = new.civs[ b ], old.civs[ b ]
				if b ~= id and other.war and before and not before.war then
					if c.friends[ b ] then Offer( "foughtFriend", b )
					elseif c.wars[ b ] then Offer( "foughtFoe", b ) end
				end
			end
		end

		local close = c.friend or c.pact
		if not c.war then
			if us.cities < was.cities then Offer( close and "ourCityLostF" or "ourCityLost" ) end
			if us.cities > was.cities then Offer( close and "ourCityNewF" or "ourCityNew" ) end
			if us.wonders > was.wonders then Offer( close and "ourWonderF" or "ourWonder" ) end
			if us.era > was.era then Offer( "ourEra" ) end
			if us.golden and not was.golden then Offer( "ourGolden" ) end
			if us.religion and not was.religion then Offer( "ourReligion" ) end
			if new.first and not old.first then Offer( "ourFirst" ) end
		end
		if us.ideology >= 0 and was.ideology < 0 and c.ideology >= 0 then
			Offer( us.ideology == c.ideology and "sameIdeology" or "otherIdeology" )
		end

		if c.cities < o.cities then Offer( "theirCityLost" ) end
		if c.cities > o.cities then Offer( "theirCityNew" ) end
		if c.wonders > o.wonders then Offer( "theirWonder" ) end
		if c.era > o.era then Offer( "theirEra" ) end
		if c.golden and not o.golden then Offer( "theirGolden" ) end
		local b = NewKey( new.ids, c.wars, o.wars )
		if b and old.civs[ b ] then Offer( "theirWar", b ) end
		b = NewKey( new.ids, o.wars, c.wars )
		if b then Offer( "theirPeace", b ) end
		b = NewKey( new.ids, c.friends, o.friends )
		if b and old.civs[ b ] then Offer( "theirFriend", b ) end
		b = NewKey( new.ids, c.denounces, o.denounces )
		if b and old.civs[ b ] then Offer( "theirDenounce", b ) end
	end

	-- no news: a remark now and then, each leader on a different turn,
	-- starting from a different topic each time
	if not old or ( new.turn + id ) % IDLE_EVERY == 0 then
		local topics = IdleTopics( id, new )
		local first = math.floor( new.turn / IDLE_EVERY ) + id
		for i = 0, #topics - 1 do
			local t = topics[ 1 + ( first + i ) % #topics ]
			offers[ #offers + 1 ] = { tag = t.tag, civ = t.civ, lux = t.lux, priority = ( c.war and 22 or 20 ) - i * 0.1 }
		end
	end
	table.sort( offers, function( a, b )
		if a.priority ~= b.priority then return a.priority > b.priority end
		return a.tag < b.tag
	end )
	return offers
end

--======================== BUBBLES ========================
-- closes at once
local function Hide()
	if #g_shown == 0 then return end
	for _, row in ipairs( g_shown ) do row.Comment:SetHide( true ) end
	g_shown = {}
	Controls.CivScrollPanel:SetSizeX( SCROLL_WIDTH )
	Controls.CivScrollPanel:ReprocessAnchoring()
	ContextPtr:ClearUpdate()
end

-- 0 = invisible, 1 = fully shown
local function Level()
	return math.max( 0, math.min( 1, g_age / FADE_IN, ( SHOW_SECONDS - g_age ) / FADE_OUT ) )
end

local function SetFade( level )
	local alpha = level * level * ( 3 - 2 * level ) -- ease in and out
	for _, row in ipairs( g_shown ) do row.CommentText:SetAlpha( alpha ) end
end

local function OnUpdate( delta )
	-- capped so a turn-start stutter does not skip the fade
	g_age = g_age + math.min( delta, 0.1 )
	if g_age >= SHOW_SECONDS then return Hide() end
	SetFade( Level() )
end

-- jumps to the fade-out, starting from the current opacity
local function FadeOut()
	if #g_shown == 0 then return end
	g_age = math.max( g_age, SHOW_SECONDS - Level() * FADE_OUT )
end

local function Show( row, text )
	row.CommentText:SetText( text )
	local w, h = row.CommentText:GetSizeVal()
	row.Comment:SetSizeVal( w + 16, h + 10 )
	row.Comment:SetHide( false )
	row.CommentText:ReprocessAnchoring()
	row.Comment:ReprocessAnchoring()
	row.CommentText:SetAlpha( 0 )
	g_shown[ #g_shown + 1 ] = row
end

local function Speak()
	local viewerID = Game.GetActivePlayer()
	local viewer = Players[ viewerID ]
	if not viewer or not viewer:IsAlive() then return end
	local old = g_memory[ viewerID ]
	-- once per turn per player
	if old and old.turn == Game.GetGameTurn() then return end
	Hide()
	local new = TakeSnapshot( viewerID )
	new.viewerID = viewerID
	g_memory[ viewerID ] = new
	g_history[ viewerID ] = g_history[ viewerID ] or {}
	local history = g_history[ viewerID ]

	-- "ourCityNew" and "ourCityNewF" count as the same type
	local function Kind( tag ) return ( tag:gsub( "F$", "" ) ) end

	local list = {}
	for _, id in ipairs( new.ids ) do
		local row = g_rows[ id ]
		if row and row.Comment and not new.civs[ id ].human then
			history[ id ] = history[ id ] or {}
			local offers = {}
			for _, offer in ipairs( Pick( id, new, old ) ) do
				local past = history[ id ][ Kind( offer.tag ) ]
				if not past or new.turn - past.turn >= COOLDOWN then offers[ #offers + 1 ] = offer end
			end
			if offers[ 1 ] then
				list[ #list + 1 ] = { id = id, row = row, offers = offers, priority = offers[ 1 ].priority,
					order = ( id + new.turn ) % GameDefines.MAX_MAJOR_CIVS }
			end
		end
	end
	table.sort( list, function( a, b )
		if a.priority ~= b.priority then return a.priority > b.priority end
		return a.order < b.order
	end )

	local us = viewer:GetName()
	local said = {} -- text already on screen this turn

	local function TrySay( item, offer )
		local kind = Kind( offer.tag )
		local past = history[ item.id ][ kind ]
		local count = past and past.count or 0
		local lines = Pool( offer.tag, new.civs[ item.id ] )
		-- each leader works through the lines in turn, skipping any already used
		for i = 0, #lines - 1 do
			local line = lines[ 1 + ( item.id * 7 + count + i ) % #lines ]
			line = line:gsub( "{(%a+)}", function( key )
				if key == "us" then return us end
				if key == "lux" then return offer.lux end
				if key == "civ" and offer.civ then
					return Locale.ConvertTextKey( Players[ offer.civ ]:GetCivilizationShortDescription() )
				end
			end )
			if not said[ line ] then
				said[ line ] = true
				history[ item.id ][ kind ] = { turn = new.turn, count = count + i + 1 }
				Show( item.row, line )
				return true
			end
		end
	end

	for _, item in ipairs( list ) do
		if #g_shown >= MAX_BUBBLES then break end
		for _, offer in ipairs( item.offers ) do
			if TrySay( item, offer ) then break end
		end
	end

	if #g_shown > 0 then
		-- widen the scroll panel so it does not clip the bubbles
		Controls.CivScrollPanel:SetSizeX( SCROLL_WIDTH + 220 )
		Controls.CivScrollPanel:ReprocessAnchoring()
		g_age = 0
		ContextPtr:SetUpdate( OnUpdate )
	end
end

-- a Lua error here must not break the ribbon
local function SafeSpeak()
	local ok, err = pcall( Speak )
	if not ok then print( "LeaderComments failed:", err ) end
end

-- only recorded here; leaders react at the next turn start
local function OnNuke( playerID, x, y, bWar, bBystander )
	g_strikes[ #g_strikes + 1 ] = playerID
end

function LeaderComments.Start( rows )
	g_rows = rows
	Events.ActivePlayerTurnStart.Add( SafeSpeak )
	Events.ActivePlayerTurnEnd.Add( FadeOut )
	Events.GameplaySetActivePlayer.Add( Hide )
	Events.AILeaderMessage.Add( Hide )
	GameEvents.NuclearDetonation.Add( OnNuke )
	SafeSpeak()
end