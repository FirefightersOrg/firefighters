// See https://svelte.dev/docs/kit/types#app.d.ts
// for information about these interfaces
import type { Session, User, SupabaseClient } from '@supabase/supabase-js';

export interface UserProfile {
	id: string;
	auth_user_id: string;
	full_name: string;
	email: string;
	status: 'active' | 'inactive';
	created_at: string;
}

declare global {
	/** File names in `static/tutorial/` at build time (see vite.config.ts). */
	const __TUTORIAL_FILES__: string[];

	namespace App {
		interface Error {
			message: string;
			code?: string;
			permission?: string;
		}
		interface Locals {
			supabase: SupabaseClient;
			safeGetSession: () => Promise<{ session: Session | null; user: User | null }>;
			session: Session | null;
			user: User | null;
			profile?: UserProfile | null;
			/**
			 * Permission codes of the active user (`[]` when anonymous or none). `null` when loading
			 * them failed: `requirePermissionIn` then answers 500 instead of 403.
			 */
			permissions?: string[] | null;
			requestId?: string;
		}
		interface PageData {
			session?: Session | null;
			user?: User | null;
			profile?: UserProfile | null;
			permissions?: string[];
			roles?: string[];
			redirectTo?: string | null;
		}
		// interface PageState {}
		// interface Platform {}
	}
}

export {};
