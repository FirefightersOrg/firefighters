import { beforeEach, describe, expect, it, vi } from 'vitest';
import { actions, load } from './+page.server';
import {
	makeLocals,
	mockSupabase,
	postRequest,
	type ActionFailure
} from '../../campaigns/test-helpers';
import { movementSettingsSchema } from '$lib/schemas/movement-settings';

const URL_PAGE = 'http://localhost:5173/configuracion/movimientos';
const RAW = {
	claim_expiry_days: 7,
	cash_max_days_without_settlement: 30,
	match_window_hours: 24,
	amount_tolerance: 0.5,
	updated_at: '2026-12-01T00:00:00Z'
};
const valid = {
	claimExpiryDays: '5',
	cashMaxDaysWithoutSettlement: '20',
	matchWindowHours: '6',
	amountTolerance: '0,50',
	reason: ' Ajuste '
};

const loadEvent = (locals: App.Locals) =>
	({ locals, url: new URL(URL_PAGE) }) as unknown as Parameters<typeof load>[0];
const actionEvent = (locals: App.Locals, fields: Record<string, string>) =>
	({
		locals,
		url: new URL(`${URL_PAGE}?/default`),
		request: postRequest(URL_PAGE, fields)
	}) as unknown as Parameters<typeof actions.default>[0];

describe('/configuracion/movimientos', () => {
	beforeEach(() => {
		vi.restoreAllMocks();
		vi.spyOn(console, 'error').mockImplementation(() => {});
	});

	describe('schema', () => {
		it('normalises the values', () => {
			expect(movementSettingsSchema.parse(valid)).toEqual({
				claimExpiryDays: 5,
				cashMaxDaysWithoutSettlement: 20,
				matchWindowHours: 6,
				amountTolerance: '0.50',
				reason: 'Ajuste'
			});
			expect(movementSettingsSchema.safeParse({ ...valid, reason: '  ' }).success).toBe(false);
		});
		it.each([
			['claimExpiryDays', '0'],
			['claimExpiryDays', '366'],
			['cashMaxDaysWithoutSettlement', '1.5'],
			['matchWindowHours', '169'],
			['matchWindowHours', ''],
			['amountTolerance', '101'],
			['amountTolerance', '0,005'],
			['amountTolerance', '-1'],
			['reason', ''],
			['reason', 'x'.repeat(1001)]
		])('rejects %s = %j', (field, value) => {
			expect(movementSettingsSchema.safeParse({ ...valid, [field]: value }).success).toBe(false);
		});
	});

	describe('load', () => {
		it('needs movement.view or movement.settings', async () => {
			await expect(
				load(loadEvent(makeLocals({ permissions: ['campaign.view'] })))
			).rejects.toMatchObject({ status: 403, body: { permission: 'movement.view' } });
		});
		it('answers 500 when the permissions failed to load', async () => {
			await expect(load(loadEvent(makeLocals({ permissions: null })))).rejects.toMatchObject({
				status: 500
			});
		});
		it('redirects anonymous users to login', async () => {
			await expect(load(loadEvent(makeLocals({ signedIn: false })))).rejects.toMatchObject({
				status: 303
			});
		});
		it('viewers read the values but cannot edit', async () => {
			const { supabase, rpc } = mockSupabase({ rpc: { data: RAW, error: null } });
			const data = (await load(
				loadEvent(makeLocals({ supabase, permissions: ['movement.view'] }))
			))!;
			expect(rpc).toHaveBeenCalledWith('movement_settings_get');
			expect(data.canEdit).toBe(false);
			expect(data.settings).toMatchObject({ claimExpiryDays: 7, amountTolerance: '0.50' });
		});
		it('settings holders can edit', async () => {
			const { supabase } = mockSupabase({ rpc: { data: RAW, error: null } });
			const data = (await load(
				loadEvent(makeLocals({ supabase, permissions: ['movement.settings'] }))
			))!;
			expect(data.canEdit).toBe(true);
		});
		it('maps a database permission error to 403', async () => {
			const { supabase } = mockSupabase({
				rpc: { data: null, error: { code: '42501', message: 'x' } }
			});
			await expect(
				load(loadEvent(makeLocals({ supabase, permissions: ['movement.view'] })))
			).rejects.toMatchObject({ status: 403 });
		});
	});

	describe('action', () => {
		it('is denied without movement.settings and never calls the database', async () => {
			const { supabase, rpc } = mockSupabase();
			const result = (await actions.default(
				actionEvent(makeLocals({ supabase, permissions: ['movement.view'] }), valid)
			)) as unknown as ActionFailure;
			expect(result.status).toBe(403);
			expect(rpc).not.toHaveBeenCalled();
		});
		it('returns field errors and does not update on invalid input', async () => {
			const { supabase, rpc } = mockSupabase({ rpc: { data: RAW, error: null } });
			const result = (await actions.default(
				actionEvent(makeLocals({ supabase, permissions: ['movement.settings'] }), {
					...valid,
					matchWindowHours: '0'
				})
			)) as unknown as ActionFailure;
			expect(result.status).toBe(400);
			expect(result.data.errors).toHaveProperty('matchWindowHours');
			expect(rpc).not.toHaveBeenCalledWith('movement_settings_update', expect.anything());
		});
		it('saves through movement_settings_update with the request id', async () => {
			const { supabase, rpc } = mockSupabase({ rpc: { data: RAW, error: null } });
			// A tampered tolerance is ignored: the stored value (RAW: 0.5) is sent unchanged.
			const result = await actions.default(
				actionEvent(makeLocals({ supabase, permissions: ['movement.settings'] }), {
					...valid,
					amountTolerance: '99'
				})
			);
			expect(result).toMatchObject({ success: true });
			expect(rpc).toHaveBeenCalledWith('movement_settings_update', {
				p_claim_expiry_days: 5,
				p_cash_max_days_without_settlement: 20,
				p_match_window_hours: 6,
				p_amount_tolerance: '0.50',
				p_reason: 'Ajuste',
				p_request_id: 'req-test'
			});
		});
		it('maps a database rejection to a message', async () => {
			const { supabase } = mockSupabase({
				rpc: { data: null, error: { code: '22023', message: 'x' } }
			});
			const result = (await actions.default(
				actionEvent(makeLocals({ supabase, permissions: ['movement.settings'] }), valid)
			)) as unknown as ActionFailure;
			expect(result.status).toBe(400);
			expect(result.data.values).toMatchObject({ matchWindowHours: '6' });
		});
	});
});
