import { ExternalLink, Mail, ShieldCheck, Trash2, FileText } from "lucide-react";
import type { LegalTab, View } from "@/lib/types";

interface LegalViewProps {
  activeTab: LegalTab;
  onSelectTab: (tab: LegalTab) => void;
  isOwner: boolean;
  onNavigate: (view: View) => void;
}

const CONTACT_EMAIL = "muhammad.kamal.hq@gmail.com";
const EFFECTIVE_DATE = "November 28, 2026";

export default function LegalView({
  activeTab,
  onSelectTab,
  isOwner,
  onNavigate,
}: LegalViewProps) {
  return (
    <div className="view-stack">
      <div className="section-heading">
        <div>
          <span className="eyebrow">Compliance & Governance</span>
          <h2>Privacy, Terms & Data Deletion</h2>
        </div>
        <p>Effective {EFFECTIVE_DATE} · Contact: {CONTACT_EMAIL}</p>
      </div>

      <div className="filter-pills">
        <button
          type="button"
          className={activeTab === "privacy" ? "active" : ""}
          onClick={() => onSelectTab("privacy")}
        >
          Privacy Policy
        </button>
        <button
          type="button"
          className={activeTab === "terms" ? "active" : ""}
          onClick={() => onSelectTab("terms")}
        >
          Terms of Service
        </button>
        <button
          type="button"
          className={activeTab === "data-deletion" ? "active" : ""}
          onClick={() => onSelectTab("data-deletion")}
        >
          Data Deletion & Opt-Out
        </button>
      </div>

      {activeTab === "privacy" && (
        <article className="panel legal-panel">
          <div className="panel-title">
            <div>
              <h2>
                <ShieldCheck size={16} style={{ display: "inline", marginRight: 7, verticalAlign: "-3px" }} />
                Privacy Policy
              </h2>
              <p>Effective date: {EFFECTIVE_DATE} · Operated by Muhammad Kamal</p>
            </div>
          </div>

          <div className="legal-body">
            <section>
              <h3>1. Overview</h3>
              <p>
                ProspectIQ (<code>https://kamal-prospectiq.vercel.app</code>) is a B2B agency lead
                intelligence tool and public portfolio showcase operated by{" "}
                <strong>Muhammad Kamal</strong>. This Privacy Policy describes what data ProspectIQ
                actually collects, where it is stored, which third-party processors receive it, and
                how individuals or businesses can exercise their privacy rights.
              </p>
            </section>

            <section>
              <h3>2. Public Portfolio Visitors (Logged Out)</h3>
              <ul>
                <li>
                  <strong>Static Demo Data Only:</strong> Logged-out visitors interact exclusively
                  with synthetic client-side demo records. Zero database queries are executed while
                  logged out.
                </li>
                <li>
                  <strong>No Non-Essential Cookies or Analytics:</strong> ProspectIQ does not use
                  advertising cookies, third-party tracking pixels, or behavioral analytics services.
                </li>
                <li>
                  <strong>Strictly Functional Local Storage:</strong> Your browser stores one
                  preference key (<code>prospectiq-theme</code>) in <code>localStorage</code> to
                  remember your Light or Dark appearance selection.
                </li>
                <li>
                  <strong>Self-Hosted Fonts:</strong> Typography (<code>DM Sans</code> and{" "}
                  <code>JetBrains Mono</code>) is bundled and served directly from this domain; no
                  font requests are sent to Google.
                </li>
                <li>
                  <strong>Hosting Logs:</strong> Vercel processes standard HTTP edge logs (IP
                  address, User-Agent, timestamp, and requested path) to deliver the web application
                  and defend against abuse.
                </li>
              </ul>
            </section>

            <section>
              <h3>3. Workspace Owner Account Data</h3>
              <p>
                ProspectIQ is a private single-owner workspace with no public registration. When the
                authorized Owner signs in via Supabase Auth (email and password), ProspectIQ stores
                the Owner&apos;s user ID, email address, display name, and role in an isolated{" "}
                <code>prospectiq</code> PostgreSQL schema and persists the authentication session
                token in browser <code>localStorage</code> until sign-out or session expiration.
              </p>
            </section>

            <section>
              <h3>4. Scraped Business &amp; Sole-Proprietor Contact Data</h3>
              <p>
                For Owner-initiated B2B prospecting, ProspectIQ collects publicly available local
                business information, including business name, city, industry category, street
                address, business telephone number, website URL and technical website audit signals
                (HTTPS/SSL, mobile viewport, CMS platform, analytics/pixel detection, load time),
                publicly listed email addresses, public social media profile URLs (Facebook,
                Instagram, LinkedIn, X/Twitter), Google Maps ratings and review counts, and Owner
                CRM outreach notes.
              </p>
              <p>
                Because sole proprietors and small local service businesses frequently publish
                personal email addresses or direct phone numbers on public directories or websites,
                certain lead records may constitute personal data under laws such as GDPR, UK GDPR,
                and CCPA/CPRA.
              </p>
            </section>

            <section>
              <h3>5. Data Sources &amp; Third-Party Processors</h3>
              <ul>
                <li>
                  <strong>Discovery &amp; Enrichment Sources:</strong>{" "}
                  <strong>SerpApi</strong> (Google Maps business listings),{" "}
                  <strong>Brave Search API</strong> (fallback web discovery),{" "}
                  <strong>publicly accessible business websites</strong> (JSON-LD structured data
                  and public Contact/About pages), <strong>Hunter.io</strong> (domain-level email
                  fallback only when free on-site extraction finds no address),{" "}
                  <strong>DuckDuckGo</strong> (public social profile fallback), and{" "}
                  <strong>public DNS resolvers</strong> (<code>1.1.1.1</code>,{" "}
                  <code>8.8.8.8</code>, <code>9.9.9.9</code>) for MX mail-server verification.
                </li>
                <li>
                  <strong>Infrastructure Processors:</strong> <strong>Supabase</strong> (PostgreSQL
                  storage in the isolated <code>prospectiq</code> schema, Authentication, and
                  Realtime strictly gated by Owner Row-Level Security), <strong>Vercel</strong>{" "}
                  (frontend hosting and authenticated <code>/api/scrape-trigger</code> execution),
                  and <strong>GitHub Actions</strong> (scheduled and Owner-dispatched Python
                  pipeline execution).
                </li>
              </ul>
            </section>

            <section>
              <h3>6. Purpose, Legal Basis &amp; Retention</h3>
              <ul>
                <li>
                  <strong>Purpose:</strong> B2B agency prospecting, website digital-health auditing,
                  outreach status tracking, and technical portfolio demonstration. Where GDPR or UK
                  GDPR applies, processing is based on legitimate business interest in B2B
                  communications (Article 6(1)(f)), balanced with direct opt-out and deletion
                  rights.
                </li>
                <li>
                  <strong>Retention:</strong> Business lead records are retained while active in the
                  Owner&apos;s outreach pipeline or until a removal/opt-out request is received.
                  Scrape job telemetry and monthly API quota counters are retained for operational
                  reliability and quota enforcement. Local developer SQLite exports or CSV downloads
                  (if generated by the Owner) are purged alongside cloud deletion requests.
                </li>
              </ul>
            </section>

            <section>
              <h3>7. Your Rights &amp; Removal Contact</h3>
              <p>
                If your business or personal contact details appear in ProspectIQ, you have the
                right to request access, correction, objection to B2B outreach, or permanent
                deletion and suppression so future automated runs do not re-collect your domain or
                email. Submit requests to{" "}
                <a href={`mailto:${CONTACT_EMAIL}?subject=ProspectIQ%20Privacy%20Request`}>
                  {CONTACT_EMAIL}
                </a>
                . Verified privacy requests are completed within <strong>30 calendar days</strong>{" "}
                (and commercial outreach opt-outs within <strong>10 business days</strong>).
              </p>
            </section>

            <section>
              <h3>8. Children&apos;s Data</h3>
              <p>
                ProspectIQ is a business-to-business platform and is not directed to individuals
                under 16 years of age. We do not knowingly collect personal data from children.
              </p>
            </section>

            <p className="legal-note">
              Contact: <a href={`mailto:${CONTACT_EMAIL}`}>{CONTACT_EMAIL}</a> · Effective{" "}
              {EFFECTIVE_DATE}. This notice is provided for transparency and operational compliance
              and does not constitute formal legal advice.
            </p>
          </div>
        </article>
      )}

      {activeTab === "terms" && (
        <article className="panel legal-panel">
          <div className="panel-title">
            <div>
              <h2>
                <FileText size={16} style={{ display: "inline", marginRight: 7, verticalAlign: "-3px" }} />
                Terms of Service
              </h2>
              <p>Effective date: {EFFECTIVE_DATE} · ProspectIQ v3.0</p>
            </div>
          </div>

          <div className="legal-body">
            <section>
              <h3>1. Acceptance of Terms</h3>
              <p>
                By accessing or viewing ProspectIQ (<code>https://kamal-prospectiq.vercel.app</code>
                ), operated by <strong>Muhammad Kamal</strong>, you agree to these Terms of Service.
                If you do not agree, discontinue use of the application.
              </p>
            </section>

            <section>
              <h3>2. Public Portfolio Preview vs. Private Owner Workspace</h3>
              <p>
                Public visitors are granted read-only, interactive access to a static demo dataset
                for portfolio evaluation. Live database records, CRM mutations, exclusion rules, and
                automated scraping triggers are strictly restricted to the authorized Owner account.
              </p>
            </section>

            <section>
              <h3>3. Acceptable Use</h3>
              <ul>
                <li>
                  Do not attempt unauthorized authentication, credential stuffing, privilege
                  escalation, or bypassing of rate limits and access controls.
                </li>
                <li>
                  Do not probe, disrupt, or overload hosting endpoints (including{" "}
                  <code>/api/scrape-trigger</code>) or underlying third-party infrastructure.
                </li>
                <li>
                  Any commercial outreach conducted by the authorized Owner using ProspectIQ data
                  must comply with applicable laws, including the US CAN-SPAM Act, GDPR/UK PECR,
                  CCPA/CPRA, and CASL.
                </li>
              </ul>
            </section>

            <section>
              <h3>4. Third-Party Services &amp; External Links</h3>
              <p>
                ProspectIQ integrates with third-party infrastructure and data providers (Supabase,
                Vercel, GitHub, SerpApi, Brave Search, Hunter.io, DuckDuckGo) and displays external
                links to third-party business websites and GitHub Actions run logs. Muhammad Kamal
                is not responsible for the availability, accuracy, or practices of external sites or
                services.
              </p>
            </section>

            <section>
              <h3>5. Disclaimers (&ldquo;AS IS&rdquo;) &amp; Limitation of Liability</h3>
              <p>
                PROSPECTIQ AND ALL DEMO OR LIVE DATA DISPLAYED WITHIN IT ARE PROVIDED STRICTLY
                &ldquo;AS IS&rdquo; AND &ldquo;AS AVAILABLE,&rdquo; WITHOUT WARRANTIES OF ANY KIND,
                WHETHER EXPRESS, IMPLIED, OR STATUTORY, INCLUDING IMPLIED WARRANTIES OF
                MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE, ACCURACY, EMAIL DELIVERABILITY,
                OR NON-INFRINGEMENT.
              </p>
              <p>
                TO THE MAXIMUM EXTENT PERMITTED BY APPLICABLE LAW, MUHAMMAD KAMAL SHALL NOT BE
                LIABLE FOR ANY INDIRECT, INCIDENTAL, SPECIAL, CONSEQUENTIAL, OR PUNITIVE DAMAGES, OR
                ANY LOSS OF PROFITS, DATA, OR BUSINESS OPPORTUNITY ARISING FROM YOUR USE OF OR
                INABILITY TO USE PROSPECTIQ.
              </p>
            </section>

            <section>
              <h3>6. Open-Source License &amp; Third-Party Attributions</h3>
              <p>
                ProspectIQ source code is licensed under the <strong>MIT License</strong> (Copyright
                &copy; 2026 Muhammad Kamal). ProspectIQ incorporates open-source software including
                React, Vite, Tailwind CSS, Recharts, Lucide Icons,{" "}
                <code>@supabase/supabase-js</code>, Python ecosystem libraries, and self-hosted{" "}
                <code>DM Sans</code> and <code>JetBrains Mono</code> fonts (SIL Open Font License
                1.1).
              </p>
            </section>

            <p className="legal-note">
              Questions regarding these Terms: <a href={`mailto:${CONTACT_EMAIL}`}>{CONTACT_EMAIL}</a>{" "}
              · Effective {EFFECTIVE_DATE}. Provided for operational clarity and not formal legal
              advice.
            </p>
          </div>
        </article>
      )}

      {activeTab === "data-deletion" && (
        <article className="panel legal-panel">
          <div className="panel-title">
            <div>
              <h2>
                <Trash2 size={16} style={{ display: "inline", marginRight: 7, verticalAlign: "-3px" }} />
                Data Deletion &amp; Outreach Opt-Out
              </h2>
              <p>How listed businesses and the workspace Owner can delete stored records</p>
            </div>
          </div>

          <div className="legal-body">
            <section>
              <h3>1. Listed Business or Sole-Proprietor Removal Request</h3>
              <p>
                If you believe your business listing, email address, or phone number has been
                indexed by ProspectIQ and would like it permanently removed and suppressed from
                future automated runs:
              </p>
              <ol>
                <li>
                  Email{" "}
                  <a href={`mailto:${CONTACT_EMAIL}?subject=ProspectIQ%20Data%20Deletion%20Request`}>
                    {CONTACT_EMAIL}
                  </a>{" "}
                  with the subject line <strong>ProspectIQ Data Deletion Request</strong>.
                </li>
                <li>
                  Include your business name, city, and the website domain or email address you want
                  removed.
                </li>
                <li>
                  Upon verification, Muhammad Kamal will delete the matching record from{" "}
                  <code>prospectiq.leads</code> (and any local export copy) and add your domain or
                  email domain to <code>prospectiq.exclusions</code> so future scrapes do not
                  re-collect it.
                </li>
              </ol>
              <p>
                Requests are fulfilled within <strong>30 calendar days</strong> (and outreach
                opt-outs within <strong>10 business days</strong>).
              </p>

              <div className="legal-actions">
                <a
                  className="primary-button"
                  style={{ textDecoration: "none", display: "inline-flex", width: "fit-content" }}
                  href={`mailto:${CONTACT_EMAIL}?subject=ProspectIQ%20Data%20Deletion%20Request&body=Business%20Name%3A%0ACity%3A%0ADomain%20or%20Email%20to%20Remove%3A%0A`}
                >
                  <Mail size={15} />
                  Email deletion request
                  <ExternalLink size={13} />
                </a>
                {isOwner && (
                  <button
                    type="button"
                    className="legal-secondary-btn"
                    onClick={() => onNavigate("settings")}
                  >
                    Open in-app Exclusion / Suppression List
                  </button>
                )}
              </div>
            </section>

            <section>
              <h3>2. Workspace Owner Data &amp; Account Deletion</h3>
              <ul>
                <li>
                  <strong>Browser Session &amp; Preferences:</strong> Signing out immediately
                  revokes your Supabase session and clears the active session token from{" "}
                  <code>localStorage</code>. Clearing site storage in your browser removes{" "}
                  <code>prospectiq-theme</code>.
                </li>
                <li>
                  <strong>Workspace Records:</strong> The Owner can remove exclusion rules and
                  manage queue items directly in the app, or purge rows inside the isolated{" "}
                  <code>prospectiq.*</code> schema via Supabase SQL Editor without affecting sibling
                  applications.
                </li>
                <li>
                  <strong>Shared Auth Account Notice:</strong> ProspectIQ shares its Supabase
                  authentication project with sibling application <strong>Cadence</strong>. Deleting
                  the underlying <code>auth.users</code> account removes login access across both
                  applications; to remove ProspectIQ data only, delete rows inside{" "}
                  <code>prospectiq.*</code> while keeping the shared auth account intact.
                </li>
              </ul>
            </section>

            <p className="legal-note">
              Data removal contact: <a href={`mailto:${CONTACT_EMAIL}`}>{CONTACT_EMAIL}</a> ·
              Effective {EFFECTIVE_DATE}.
            </p>
          </div>
        </article>
      )}
    </div>
  );
}
