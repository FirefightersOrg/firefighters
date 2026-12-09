# Supabase Initialization (`src/lib/supabase/`)

Supabase client/server initialization helpers. Keep free of business rules; domain code must never import from here.

- There is deliberately no browser client: the session cookie is `httpOnly`, so page JavaScript cannot read it (SAN-198).
- `server.ts` — cookie-aware server client (anon key).
- The service-role client lives in `src/lib/server/supabase/admin.ts` and must never be imported from here.
