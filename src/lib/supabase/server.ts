import { createServerClient } from '@supabase/ssr';
import type { RequestEvent } from '@sveltejs/kit';
import { env } from '$env/dynamic/public';

/**
 * Session cookie attributes. `httpOnly` keeps the session out of reach of page JavaScript (XSS);
 * the app never uses Supabase from the browser, and token refresh happens server-side in
 * `hooks.server.ts`. `secure` is left to SvelteKit's default: on for https, off for
 * http://localhost so local development keeps working.
 */
export const SESSION_COOKIE_OPTIONS = { path: '/', httpOnly: true, sameSite: 'lax' } as const;

/** Cookie-aware Supabase client for server load functions, hooks and actions (anon key only). */
export function createSupabaseServerClient(event: Pick<RequestEvent, 'cookies'>) {
	return createServerClient(env.PUBLIC_SUPABASE_URL!, env.PUBLIC_SUPABASE_ANON_KEY!, {
		cookies: {
			getAll: () => event.cookies.getAll(),
			setAll: (cookiesToSet) => {
				cookiesToSet.forEach(({ name, value, options }) =>
					event.cookies.set(name, value, { ...options, ...SESSION_COOKIE_OPTIONS })
				);
			}
		}
	});
}
