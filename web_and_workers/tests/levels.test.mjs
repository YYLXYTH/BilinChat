import assert from 'node:assert/strict';
import test from 'node:test';
import {
	EXP_DAILY_CAP,
	EXP_PER_MESSAGE,
	computeExpGain,
	expForLevel,
	levelFromExp,
	levelProgress,
	utcDateKey
} from '../worker/src/levels.js';

test('levelFromExp uses sqrt curve and starts at LV1', () => {
	assert.equal(levelFromExp(0), 1);
	assert.equal(levelFromExp(-50), 1);
	assert.equal(levelFromExp('abc'), 1);
	assert.equal(levelFromExp(49), 1);
	assert.equal(levelFromExp(50), 2);
	assert.equal(levelFromExp(200), 3);
	assert.equal(levelFromExp(450), 4);
	assert.equal(expForLevel(1), 0);
	assert.equal(expForLevel(2), 50);
	assert.equal(expForLevel(3), 200);
});

test('levelProgress reports progress within current level', () => {
	assert.deepEqual(levelProgress(0), {
		level: 1,
		exp: 0,
		currentLevelExp: 0,
		nextLevelExp: 50,
		progress: 0
	});
	const mid = levelProgress(125);
	assert.equal(mid.level, 2);
	assert.equal(mid.progress, 0.5);
});

test('utcDateKey formats UTC calendar date', () => {
	assert.equal(utcDateKey(new Date('2026-12-25T23:59:59.000Z')), '2026-12-25');
	assert.equal(utcDateKey(new Date('2026-12-26T00:00:01.000Z')), '2026-12-26');
});

test('computeExpGain grants capped exp per day and rolls over by UTC date', () => {
	const day = new Date('2026-12-25T08:00:00.000Z');
	const first = computeExpGain({ exp: 0, exp_date: '', exp_today: 0 }, day);
	assert.equal(first.gain, EXP_PER_MESSAGE);
	assert.equal(first.exp, 5);
	assert.equal(first.expToday, EXP_PER_MESSAGE);
	assert.equal(first.expDate, '2026-12-25');

	const nearCap = computeExpGain({ exp: 495, exp_date: '2026-12-25', exp_today: EXP_DAILY_CAP - 2 }, day);
	assert.equal(nearCap.gain, 2);
	assert.equal(nearCap.expToday, EXP_DAILY_CAP);

	const capped = computeExpGain({ exp: 500, exp_date: '2026-12-25', exp_today: EXP_DAILY_CAP }, day);
	assert.equal(capped.gain, 0);
	assert.equal(capped.exp, 500);

	const nextDay = computeExpGain(
		{ exp: 500, exp_date: '2026-12-25', exp_today: EXP_DAILY_CAP },
		new Date('2026-12-26T00:10:00.000Z')
	);
	assert.equal(nextDay.gain, EXP_PER_MESSAGE);
	assert.equal(nextDay.exp, 505);
	assert.equal(nextDay.expToday, EXP_PER_MESSAGE);
});
