-- viDuty: the ped models each kind of call makes its people from
-- (require("viduty/call_pools")), written by tools/voice/make_call_pools.py from
-- tools/voice/voice_models.csv: change that, not this. [call kind] = a list of
-- { name = ped model name, male = bool }; 15 a kind. A kind not listed (or an empty
-- list) keeps the old way: people who are about, else made from models near.
-- Each model has one voice (voice_models.luau), so these are also the voices that
-- record that kind's call lines.
return {
}
