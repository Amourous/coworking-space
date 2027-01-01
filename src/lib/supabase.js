import { createClient } from '@neon/neon-js/supabase'

// Neon Auth (Better Auth) + Neon Data API (PostgREST) behind the
// Supabase-compatible client API the app already uses.
// Public endpoints only (not secrets); set in netlify.toml
// [build.environment] or a local .env. allowAnonymous lets
// signed-out visitors read public spaces/cafeteria/testimonials
// (RLS grants the `anonymous` role SELECT on those tables).
const authUrl = import.meta.env.VITE_NEON_AUTH_URL
const dataApiUrl = import.meta.env.VITE_NEON_DATA_API_URL

if (!authUrl || !dataApiUrl) {
  throw new Error('Missing Neon environment variables (VITE_NEON_AUTH_URL / VITE_NEON_DATA_API_URL).')
}

export const neon = createClient({
  auth: { url: authUrl, allowAnonymous: true },
  dataApi: { url: dataApiUrl },
})

// Backwards-compatible alias: existing callers import { supabase }.
export const supabase = neon
