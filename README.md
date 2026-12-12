# OmniSpace

Next.js app connected to Supabase and deployed on Vercel.

## Local development

1. `npm install`
2. Copy `.env.example` to `.env.local` and fill in the values.
3. `npm run dev`, then open http://localhost:3000 and http://localhost:3000/api/health

## Deploy

Push to `main`. Vercel builds and deploys automatically.
Environment variables live in Vercel under Project Settings, Environment Variables.
