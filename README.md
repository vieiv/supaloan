# Supaloan: What Did That Branch Say?

Anonymous reports about what people were told at Korean bank branches about jeonse, mortgage, and credit loans.

Live: https://vieiv.github.io/supaloan/

Single-file app (`index.html`, no build step) on Supabase:
- **Database**: public reads; anonymous Auth sessions required to submit or flag reports.
- **Realtime**: new reports appear for everyone without refresh
- **Reports**: optional offered rate, limit, processing time, and requested documents; anonymous readers can confirm reports with “Same here.”
- **Browse**: shareable branch search and freshness filters, confirmation sorting, and branch summaries with outcome counts and median reported terms. Summaries are not recommendations.

## Deploy on GitHub Pages

1. In the Supabase dashboard, enable **Anonymous Sign-Ins** under Authentication → Providers. CAPTCHA is optional and can be added later; enabling it requires adding CAPTCHA token handling to the client first.
2. For a new database, run `schema.sql` in the Supabase SQL Editor. For an existing deployment, apply only the migration sections it does not already have. Coordinate the v2 anonymous-only write policy with the client cutover; apply the additive v4 section before deploying the v4 client and reload the PostgREST schema cache.
3. Check the project URL and public anon key in `index.html`. Never put the service-role key in the client.
4. In the GitHub repository, go to **Settings → Pages**, choose **Deploy from a branch**, and select **main** and **/ (root)**. No build or install command is needed.
5. Open the Pages URL, submit a test report, and verify it appears in a second tab without a refresh. Delete the test report afterward.

Built at Supabase Builder Day.
