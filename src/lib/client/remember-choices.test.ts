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
	it('ignores corrupt storage and invalid values, and a later save replaces them (SAN-185)', () => {
		localStorage.setItem('firefighters:choices:u:c', '{not json');
		expect(readChoices('u', 'c', ['a'])).toEqual({});
		saveChoice('u', 'c', { paymentMethod: 'cash' });
		expect(readChoices('u', 'c')).toEqual({ paymentMethod: 'cash' });

		localStorage.setItem(
			'firefighters:choices:u:d',
			JSON.stringify({ collectorId: 42, paymentMethod: 'cheque' })
		);
		expect(readChoices('u', 'd', ['42'])).toEqual({});
		localStorage.setItem('firefighters:choices:u:e', 'null');
		expect(readChoices('u', 'e')).toEqual({});
		saveChoice('u', 'e', { collectorId: 'a' });
		expect(readChoices('u', 'e', ['a'])).toEqual({ collectorId: 'a' });
	});
	it('an empty collector never erases the remembered one (SAN-185)', () => {
		saveChoice('u', 'c', { collectorId: 'a', paymentMethod: 'transfer' });
		saveChoice('u', 'c', { collectorId: '' });
		expect(readChoices('u', 'c', ['a'])).toEqual({ collectorId: 'a', paymentMethod: 'transfer' });
	});
	it('clears every user when signed out without the logout form (SAN-185)', () => {
		saveChoice('u', 'c', { collectorId: 'a' });
		saveChoice('v', 'c', { paymentMethod: 'transfer' });
		localStorage.setItem('unrelated', 'kept');
		clearChoices(null);
		expect(readChoices('u', 'c', ['a'])).toEqual({});
		expect(readChoices('v', 'c')).toEqual({});
		expect(localStorage.getItem('unrelated')).toBe('kept');
		saveChoice('u', 'c', { collectorId: 'a' });
		clearChoices('');
		expect(readChoices('u', 'c', ['a'])).toEqual({ collectorId: 'a' });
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
