// Where the pairing server is. Both empty: the web version pairs through the
// older Cloudflare relay instead (see relay.js).
//
// Leave this file as it is in the repository. The deploy fills it in from the
// repository's Actions variables SUPABASE_URL and SUPABASE_ANON_KEY (see
// .github/workflows/pages.yml). To try Supabase on your own machine, put the
// two values in here for the time being and don't commit them.
//
// The anon key is meant to be public: it only lets a browser sign in
// anonymously and call the functions in supabase/migrations, which check who
// is asking.

export const SUPABASE_URL = '';
export const SUPABASE_ANON_KEY = '';
