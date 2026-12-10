# Supaloan: What Did That Branch Say?

Anonymous reports about what people were told at Korean bank branches about jeonse, mortgage, and credit loans.

Single-file app (`index.html`, no build step) on Supabase:
- **Database**: public reads; anonymous Auth sessions required to submit or flag reports.
- **Realtime**: new reports appear for everyone without refresh

## Deploy on Vercel

1. In the Supabase dashboard, enable **Anonymous Sign-Ins** under Authentication → Providers. CAPTCHA is optional and can be added later; enabling it requires adding CAPTCHA token handling to the client first.
2. For a new database, run `schema.sql` in the Supabase SQL Editor. For an existing deployment, apply only the marked v2 migration, coordinating the anonymous-only insert policy and `user_id` requirement with the client cutover so the old client can still submit until the new client is live.
3. Check the project URL and public anon key in `index.html`. Never put the service-role key in the client.
4. Connect the public GitHub repository to the owner's Vercel account, import it, use the repository root and the **Other** framework preset. Deploy the static files using `vercel.json`; no build or install command is needed.
5. Check the Vercel deployment by submitting a test report and verifying it appears in a second tab without a refresh before switching over to the new URL.

Built at Supabase Builder Day.
