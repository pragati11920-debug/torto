# Torto — Google sign-in setup

Google OAuth is implemented in the frontend, and account records are protected by Supabase row-level security. Enable the provider before using the login.

1. Open Google Auth Platform (https://console.cloud.google.com/auth/overview), create/select a Google Cloud project, configure the OAuth consent screen and audience, and enable only openid, email, profile scopes.
2. Create a Web application OAuth client at https://console.cloud.google.com/auth/clients .
   - Authorized JavaScript origin: https://torto-alpha.vercel.app
   - Authorized redirect URI: https://wrsfbuktmujrsbljavqx.supabase.co/auth/v1/callback
3. In Supabase Google provider settings (https://supabase.com/dashboard/project/wrsfbuktmujrsbljavqx/auth/providers?provider=Google), enter the client ID and secret directly, enable Google, and save. Never commit the secret.
4. In Supabase Auth URL Configuration (https://supabase.com/dashboard/project/wrsfbuktmujrsbljavqx/auth/url-configuration), set Site URL to https://torto-alpha.vercel.app and allow https://torto-alpha.vercel.app/ as a redirect URL.
5. If the Google application is in Testing, add intended test Google accounts as test users. Publish the OAuth application when ready for broader access.
6. Test sign-in, save a task, open the same account on a second browser, then sign out. Sign in with another account to verify isolation.

Torto account data is stored in Supabase, not Google Drive. RLS allows authenticated users to select, insert, and update their own record only; guests cannot access account records. Account data is kept in memory in the app rather than persisted to the guest local-storage key; sign out to remove the authenticated session. Account data is not end-to-end encrypted, and project administrators with privileged database access can access it. Guest data can be explicitly imported into a new account. Cross-device conflicts require choosing a version; unsynced offline changes require a successful sync before signing out.

Official setup: https://supabase.com/docs/guides/auth/social-login/auth-google
