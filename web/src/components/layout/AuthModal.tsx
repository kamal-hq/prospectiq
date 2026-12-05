import { LockKeyhole, X } from "lucide-react";
import { useState, type FormEvent } from "react";
import { getAuthCallbackUrl, getSupabaseClient, isSupabaseConfigured } from "@/lib/supabase";
import type { LegalTab } from "@/lib/types";

interface AuthModalProps {
  open: boolean;
  externalError?: string;
  recoveryMode?: boolean;
  onClose: () => void;
  onSignedIn: () => void;
  onPasswordUpdated?: () => void;
  onOpenLegal?: (tab: LegalTab) => void;
}

export default function AuthModal({
  open,
  externalError = "",
  recoveryMode = false,
  onClose,
  onSignedIn,
  onPasswordUpdated,
  onOpenLegal,
}: AuthModalProps) {
  const [email, setEmail] = useState("");
  const [password, setPassword] = useState("");
  const [newPassword, setNewPassword] = useState("");
  const [confirmPassword, setConfirmPassword] = useState("");
  const [submitting, setSubmitting] = useState(false);
  const [error, setError] = useState("");
  const [notice, setNotice] = useState("");

  if (!open) return null;

  const configured = isSupabaseConfigured();
  const displayError = error || externalError;

  const handleSubmit = async (e: FormEvent) => {
    e.preventDefault();
    setError("");
    setNotice("");

    if (!configured) {
      setError(
        "Supabase publishable env vars (NEXT_PUBLIC_SUPABASE_URL / NEXT_PUBLIC_SUPABASE_ANON_KEY) are not configured.",
      );
      return;
    }

    if (!email.trim() || !password) {
      setError("Enter your Owner email and password.");
      return;
    }

    setSubmitting(true);
    try {
      const supabase = getSupabaseClient();
      const { error: signInError } = await supabase.auth.signInWithPassword({
        email: email.trim(),
        password,
      });
      if (signInError) {
        setError(signInError.message);
        return;
      }
      setPassword("");
      onSignedIn();
    } catch (err) {
      setError(err instanceof Error ? err.message : "Authentication failed.");
    } finally {
      setSubmitting(false);
    }
  };

  const handlePasswordUpdate = async (e: FormEvent) => {
    e.preventDefault();
    setError("");
    setNotice("");

    if (!configured) {
      setError("Supabase client is not configured.");
      return;
    }
    if (newPassword.length < 10) {
      setError("New password must be at least 10 characters.");
      return;
    }
    if (newPassword !== confirmPassword) {
      setError("Passwords do not match.");
      return;
    }

    setSubmitting(true);
    try {
      const supabase = getSupabaseClient();
      const { error: updateError } = await supabase.auth.updateUser({
        password: newPassword,
      });
      if (updateError) {
        setError(updateError.message);
        return;
      }
      setNewPassword("");
      setConfirmPassword("");
      onPasswordUpdated?.();
    } catch (err) {
      setError(err instanceof Error ? err.message : "Could not update password.");
    } finally {
      setSubmitting(false);
    }
  };

  const handleResetPassword = async () => {
    setError("");
    setNotice("");
    if (!configured || !email.trim()) {
      setError("Enter your Owner email address first.");
      return;
    }
    setSubmitting(true);
    try {
      const supabase = getSupabaseClient();
      const { error: resetError } = await supabase.auth.resetPasswordForEmail(email.trim(), {
        redirectTo: getAuthCallbackUrl(),
      });
      if (resetError) {
        setError(resetError.message);
      } else {
        setNotice("Password reset link sent. Check your inbox.");
      }
    } catch (err) {
      setError(err instanceof Error ? err.message : "Could not send password reset email.");
    } finally {
      setSubmitting(false);
    }
  };

  return (
    <div className="modal-backdrop" onMouseDown={onClose}>
      <div className="auth-modal" onMouseDown={(e) => e.stopPropagation()}>
        <button className="modal-close" type="button" onClick={onClose} aria-label="Close">
          <X size={18} />
        </button>
        <div className="auth-icon">
          <LockKeyhole size={22} />
        </div>
        <span className="eyebrow">
          {recoveryMode ? "Password Recovery" : "Private Owner Access"}
        </span>
        <h2>{recoveryMode ? "Set a new Owner password." : "Unlock ProspectIQ live data."}</h2>
        <p>
          {recoveryMode
            ? "Choose a strong new password (minimum 10 characters). Note: your account is shared across co-hosted projects."
            : "Public visitors explore static demo data only. Sign in with an authorized owner account to access live leads, CRM notes, and scraper automation."}
        </p>

        {recoveryMode ? (
          <form className="auth-form" onSubmit={handlePasswordUpdate}>
            {displayError && <div className="auth-error">{displayError}</div>}
            <label>
              New Password
              <input
                type="password"
                value={newPassword}
                onChange={(e) => setNewPassword(e.target.value)}
                placeholder="At least 10 characters"
                autoComplete="new-password"
                minLength={10}
                required
              />
            </label>
            <label>
              Confirm New Password
              <input
                type="password"
                value={confirmPassword}
                onChange={(e) => setConfirmPassword(e.target.value)}
                placeholder="Repeat your new password"
                autoComplete="new-password"
                minLength={10}
                required
              />
            </label>
            <button className="dispatch-button" type="submit" disabled={submitting}>
              {submitting ? "Updating password..." : "Update Owner password"}
            </button>
          </form>
        ) : (
          <form className="auth-form" onSubmit={handleSubmit}>
            {displayError && <div className="auth-error">{displayError}</div>}
            {notice && <div className="auth-notice">{notice}</div>}
            <label>
              Owner Email
              <input
                type="email"
                value={email}
                onChange={(e) => setEmail(e.target.value)}
                placeholder="name@company.com"
                autoComplete="email"
                required
              />
            </label>
            <label>
              Password
              <input
                type="password"
                value={password}
                onChange={(e) => setPassword(e.target.value)}
                placeholder="Enter your password"
                autoComplete="current-password"
                required
              />
            </label>
            <button className="dispatch-button" type="submit" disabled={submitting}>
              {submitting ? "Verifying Owner session..." : "Sign in as Owner"}
            </button>
          </form>
        )}

        <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center" }}>
          {!recoveryMode ? (
            <button
              className="text-button"
              type="button"
              onClick={handleResetPassword}
              disabled={submitting}
            >
              Forgot password?
            </button>
          ) : (
            <span />
          )}
          <button className="text-button" type="button" onClick={onClose}>
            Continue demo preview
          </button>
        </div>

        {onOpenLegal && (
          <div className="auth-legal">
            <button
              type="button"
              onClick={() => {
                onClose();
                onOpenLegal("privacy");
              }}
            >
              Privacy Policy
            </button>
            <span>·</span>
            <button
              type="button"
              onClick={() => {
                onClose();
                onOpenLegal("terms");
              }}
            >
              Terms of Service
            </button>
            <span>·</span>
            <button
              type="button"
              onClick={() => {
                onClose();
                onOpenLegal("data-deletion");
              }}
            >
              Data Deletion
            </button>
          </div>
        )}
      </div>
    </div>
  );
}
