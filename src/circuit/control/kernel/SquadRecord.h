#pragma once
// Owner 2026-12-25: a named battlegroup (control/group/BattleSquads.h: Brush Guard,
// Commander Intercept, Artillery Screen, heavy squads, waves...) as one record of the
// unit monitor's "groups" payload (control/group/GroupMonitor.h). Engine-free
// (tests/squad_record_test.cpp); the widget's parser is tested against this text
// (tests/unit_monitor_widget_test.py).
//
//   S,<id>,<label>,<template>,<kind>,<state>,<order>,<launched>,<dive>,<task id>,<target>,
//     <x>,<z>,<goal x>,<goal z>,<own value>,<hostile value>,<momentum>,<killed>,<lost>,<age s>,
//     <member>:<member>:...,<escorted unit>:...
//
// <id> is the squad number of the "SQUAD:" and "DEFENSE:" log lines. <task id> is the T
// record of the squad's own route task ("-": none), which the widget drops as a duplicate.
// A goal or target the squad does not have is -1. New fields go at the end.
// Cost: O(members + escorted units) per record, built only while a monitor lease is held.
#include "control/kernel/BattleGroup.h"
#include "control/kernel/DefensiveGroup.h"

#include <cmath>
#include <cstdio>
#include <string>
#include <vector>

namespace circuit::squad_record {

struct View {
	int id = -1;
	std::string label, templateName, taskId;
	int defense = 0;       // 0 none, 1 intercept, 2 brush guard, 3 artillery guard, 4 frontline assault
	int defenseState = 0;  // CBattleSquads::DefenseState
	defensive::Phase phase = defensive::Phase::GATHER;
	bool reserve = false;
	int reserveMode = 0;   // CBattleSquads::ReserveMode
	bool escort = false, launched = false, homeward = false, dive = false;
	int shellMode = 0;     // 1 charging the shooter, 2 pulling out of its reach
	battle_group::Order order = battle_group::Order::NONE;
	int target = -1;
	float x = -1.f, z = -1.f, goalX = -1.f, goalZ = -1.f;
	float own = 0.f, hostile = 0.f, momentum = 0.f, killed = 0.f, lost = 0.f;
	int ageSeconds = 0;
	std::vector<int> members, escorted;
};

inline const char* Kind(const View& v) {
	switch (v.defense) {
		case 1: return "intercept"; case 2: return "brush"; case 3: return "guard"; case 4: return "assault";
	}
	return v.reserve ? "reserve" : v.escort ? "escort" : "battle";
}

// What the squad is doing, in one word: the first rule that applies.
inline const char* State(const View& v) {
	if (!v.launched) return v.shellMode == 2 ? "leaving_shelling" : "gathering";
	if (v.homeward) return "walking_home";
	if (v.defense == 1) {
		if (v.defenseState == 6) return "patrolling";
		if (v.defenseState == 7) return "unreachable";
		return v.order == battle_group::Order::NONE ? "seeking" : battle_group::Name(v.order);
	}
	if (v.defense != 0) {
		if (v.defenseState == 1) return "blocked_by_heavy_porc";
		switch (v.phase) {
			case defensive::Phase::GATHER: return "gathering"; case defensive::Phase::APPROACH: return "approaching";
			case defensive::Phase::SWEEP: return "sweeping"; case defensive::Phase::PEEL: return "pulling_back";
			case defensive::Phase::REPAIR: return "repairing"; case defensive::Phase::GUARD: return "guarding";
			case defensive::Phase::ASSAULT: return v.defenseState == 5 ? "seeking" : "assaulting";
		}
		return "?";
	}
	if (v.reserve) {
		switch (v.reserveMode) {
			case 0: return "holding_post"; case 1: return "pushing"; case 2: return "sniping"; case 3: return "outnumbered";
			case 4: return "advancing_lane"; case 5: return "returning_to_post";
		}
		return "?";
	}
	if (v.shellMode == 1) return "charging_shooter";
	if (v.shellMode == 2) return "leaving_shelling";
	return battle_group::Name(v.order);
}

// Script names a squad: keep the record's separators out of it.
inline std::string Clean(const std::string& s) {
	std::string out = s;
	for (char& c : out) if (c == ',' || c == ';' || c == ':' || c == '|' || c == '\n' || c == '\r') c = ' ';
	return out;
}

inline std::string Format(const View& v) {
	const auto num = [](float value, int decimals) {
		char buf[48];
		std::snprintf(buf, sizeof(buf), "%.*f", decimals, std::isfinite(value) ? double(value) : 0.);
		return std::string(buf);
	};
	const auto ids = [](const std::vector<int>& list) {
		std::string out;
		for (int id : list) { if (!out.empty()) out += ':'; out += std::to_string(id); }
		return out;
	};
	std::string out = "S," + std::to_string(v.id) + "," + Clean(v.label) + "," + Clean(v.templateName);
	out += std::string(",") + Kind(v) + "," + State(v) + "," + battle_group::Name(v.order);
	out += std::string(",") + (v.launched ? "1" : "0") + "," + (v.dive ? "1" : "0");
	out += "," + (v.taskId.empty() ? std::string("-") : v.taskId) + "," + std::to_string(v.target);
	out += "," + num(v.x, 0) + "," + num(v.z, 0) + "," + num(v.goalX, 0) + "," + num(v.goalZ, 0);
	out += "," + num(v.own, 0) + "," + num(v.hostile, 0) + "," + num(v.momentum, 2);
	out += "," + num(v.killed, 0) + "," + num(v.lost, 0) + "," + std::to_string(v.ageSeconds);
	out += "," + ids(v.members) + "," + ids(v.escorted) + ";";
	return out;
}

} // namespace circuit::squad_record
