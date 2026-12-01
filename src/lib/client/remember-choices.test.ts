import { beforeEach, describe, expect, it, vi } from 'vitest';
import { clearChoices, readChoices, saveChoice } from './remember-choices';

function storage() {
	const items = new Map<string, string>();
	return {
		get length() {
			return items.size;
		},
		key: (i: number) => [...items.keys()][i] ?? null,
		getItem: (key: string) => items.get(key) ?? null,
		setItem: (key: string, value: string) => {
			items.set(key, value);
		},
		removeItem: (key: string) => {
			items.delete(key);
		}
	};
}

beforeEach(() => vi.stubGlobal('localStorage', storage()));

describe('remembered choices', () => {
	it('scopes choices to user and campaign and only retains the allowed fields', () => {
		saveChoice('u', 'c', { collectorId: 'a' });
		saveChoice('u', 'c', { paymentMethod: 'transfer' });
		expect(readChoices('u', 'c', ['a'])).toEqual({ collectorId: 'a', paymentMethod: 'transfer' });
		expect(readChoices('v', 'c', ['a'])).toEqual({});
		expect(readChoices('u', 'd', ['a'])).toEqual({});
	});
	it('ignores a collector that is no longer active', () => {
		saveChoice('u', 'c', { collectorId: 'a', paymentMethod: 'cash' });
		expect(readChoices('u', 'c', ['b'])).toEqual({ paymentMethod: 'cash' });
	});
	it('clears every campaign for the signed-out user only', () => {
		saveChoice('u', 'c', { collectorId: 'a' });
		saveChoice('u', 'd', { paymentMethod: 'cash' });
		saveChoice('v', 'c', { paymentMethod: 'transfer' });
		clearChoices('u');
		expect(readChoices('u', 'c', ['a'])).toEqual({});
		expect(readChoices('u', 'd')).toEqual({});
		expect(readChoices('v', 'c')).toEqual({ paymentMethod: 'transfer' });
	});
	it('survives inaccessible storage', () => {
		vi.stubGlobal('localStorage', {
			getItem() {
				throw Error();
			},
			get length() {
				throw Error();
			}
		});
		expect(readChoices('u', 'c')).toEqual({});
		expect(() => saveChoice('u', 'c', { paymentMethod: 'cash' })).not.toThrow();
		expect(() => clearChoices('u')).not.toThrow();
	});
});
