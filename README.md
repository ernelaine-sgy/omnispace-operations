# OmniSpace

Operations dashboard: Next.js on Vercel, Supabase for data and sign-in.

## Run locally

1. `npm install`
2. Copy `.env.example` to `.env.local` and fill in the values.
3. `npm run dev` and open http://localhost:3000

## Deploy

Push to `main`. Vercel builds and deploys automatically.
Set the environment variables in Vercel under Project Settings, Environment Variables.

## Where to start

Read `docs/ARCHITECTURE.md`. To change navigation, organizations or the app name,
edit `lib/config.js`.
