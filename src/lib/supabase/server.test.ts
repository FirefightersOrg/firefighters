import { describe, expect, it, vi } from 'vitest';

const capture = vi.hoisted(() => ({ setAll: undefined as undefined | ((c: unknown[]) => void) }));

vi.mock('@supabase/ssr', () => ({
	createServerClient: (
		_u: string,
		_k: string,
		opts: { cookies: { setAll: typeof capture.setAll } }
	) => {
		capture.setAll = opts.cookies.setAll;
		return {};
	}
}));
vi.mock('$env/dynamic/public', () => ({
	env: { PUBLIC_SUPABASE_URL: 'http://x', PUBLIC_SUPABASE_ANON_KEY: 'k' }
}));

import { createSupabaseServerClient } from './server';

describe('createSupabaseServerClient session cookies', () => {
	it('writes session cookies httpOnly, lax, path / (overriding library options)', () => {
		const set = vi.fn();
		createSupabaseServerClient({ cookies: { getAll: () => [], set } } as never);
		capture.setAll!([
			{
				name: 'sb-x-auth-token',
				value: 'v',
				options: { httpOnly: false, sameSite: 'strict', maxAge: 10 }
			}
		]);
		expect(set).toHaveBeenCalledWith('sb-x-auth-token', 'v', {
			httpOnly: true,
			sameSite: 'lax',
			path: '/',
			maxAge: 10
		});
	});

	it('does not force secure, so http://localhost keeps working', () => {
		const set = vi.fn();
		createSupabaseServerClient({ cookies: { getAll: () => [], set } } as never);
		capture.setAll!([{ name: 'a', value: 'b', options: {} }]);
		expect(set.mock.calls[0][2]).not.toHaveProperty('secure');
	});
});
