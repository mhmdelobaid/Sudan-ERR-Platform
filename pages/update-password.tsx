import { useState, useEffect } from 'react';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { useTranslation } from 'next-i18next';
import Image from 'next/image';
import Input from '../components/ui/Input';
import Button from '../components/ui/Button';
import { newSupabase } from '../services/newSupabaseClient';
import { isUnlocked } from '../services/appLock';
import Icon from '../components/ui/Icon';

const LogoImage = '/brand/err-logo.png';

// A password link can be opened twice (a double tap, a reload, a link preview). The first open uses the
// one-time token and signs the person in; the second can't use it again. Remember which tokens this tab
// already used, so the second open goes straight to the form instead of saying "link invalid" (30 Nov 2026).
const USED_KEY = 'pw-link-used';
const usedTokens = (): string[] => { try { return JSON.parse(sessionStorage.getItem(USED_KEY) || '[]'); } catch { return []; } };
const markUsed = (h: string) => { try { sessionStorage.setItem(USED_KEY, JSON.stringify([...usedTokens(), h].slice(-5))); } catch { /* private mode */ } };

const UpdatePassword = () => {
    const [password, setPassword] = useState('');
    const [confirmPassword, setConfirmPassword] = useState('');
    const [showPassword, setShowPassword] = useState(false);
    const [showConfirmPassword, setShowConfirmPassword] = useState(false);
    const [isLoading, setIsLoading] = useState(false);
    const [error, setError] = useState('');
    // 'checking' while the link is read, 'ready' when there is a session to set the password on, 'invalid' otherwise
    const [linkState, setLinkState] = useState<'checking' | 'ready' | 'invalid' | 'saved'>('checking');
    // Whose password is being set: shown on the form so nobody changes the wrong account's password
    const [accountEmail, setAccountEmail] = useState<string | null>(null);
    
    const router = useRouter();
    const { t, i18n } = useTranslation('login');

    // The page is opened from three kinds of link:
    //  1. ?token_hash=...&type=recovery  — a link an admin copied, or the email template that uses {{ .TokenHash }}
    //  2. #access_token=...              — the default Supabase email sent by the app's server
    //  3. ?code=...                       — "Forgot password" asked in this same browser (the client handles it)
    useEffect(() => {
        let cancelled = false;
        (async () => {
            // Wait for the client to finish its own reading of the URL first.
            await newSupabase.auth.getSession();
            const url = new URL(window.location.href);
            const hash = new URLSearchParams(url.hash.replace(/^#/, ''));
            const tokenHash = url.searchParams.get('token_hash');
            let failed = !!(hash.get('error_code') || url.searchParams.get('error_code'));

            if (!failed && tokenHash && !usedTokens().includes(tokenHash)) {
                const { error: otpError } = await newSupabase.auth.verifyOtp({ token_hash: tokenHash, type: 'recovery' });
                if (!otpError) markUsed(tokenHash);
                failed = !!otpError;
            } else if (!failed && hash.get('access_token') && hash.get('refresh_token')) {
                const { error: sessionError } = await newSupabase.auth.setSession({
                    access_token: hash.get('access_token') as string,
                    refresh_token: hash.get('refresh_token') as string,
                });
                failed = !!sessionError;
            }
            // Keep tokens out of the address bar and browser history.
            if (tokenHash || url.hash) window.history.replaceState(window.history.state, '', url.pathname);

            const { data: { session } } = await newSupabase.auth.getSession();
            // A link already used in this tab (opened twice) still signed the person in: let them set the password.
            const reused = !!tokenHash && usedTokens().includes(tokenHash);
            if (!cancelled) {
                setAccountEmail(session?.user?.email || null);
                setLinkState(session && (!failed || reused) ? 'ready' : 'invalid');
            }
        })().catch(() => { if (!cancelled) setLinkState('invalid'); });
        return () => { cancelled = true; };
    }, []);

    const handleUpdatePassword = async (e: React.FormEvent) => {
        e.preventDefault();
        
        if (password !== confirmPassword) {
            setError(t('passwordsDoNotMatch'));
            return;
        }
        if (password.length < 8) {
            setError(t('passwordTooShort'));
            return;
        }

        setIsLoading(true);
        setError('');

        try {
            const { error: updateError } = await newSupabase.auth.updateUser({
                password: password
            });

            if (updateError) {
                setError(t('passwordUpdateError'));
            } else {
                // Sign out here and let them sign in with the new password
                await newSupabase.auth.signOut({ scope: 'local' }).catch(() => undefined);
                // Opened from inside the app: go to sign in. Opened from an email: the app needs the calculator code first.
                if (isUnlocked()) router.push('/login?password=updated');
                else setLinkState('saved');
            }
        } catch (err) {
            setError(t('unexpectedError'));
        } finally {
            setIsLoading(false);
        }
    };

    return (
        <div className="flex flex-col items-center justify-center min-h-screen px-4 bg-gray-50">
            <div className="flex flex-col items-center mb-6">
                <Image
                    src={LogoImage}
                    alt={t('logoAlt')}
                    width={100}
                    height={100}
                    className="mb-2"
                    priority
                />
                <h1 className="text-xl font-bold text-center">{t('updatePasswordTitle')}</h1>
                {linkState === 'ready' && <p className="mt-2 text-center text-gray-600 max-w-xs">{t('updatePasswordHint')}</p>}
                {linkState === 'ready' && accountEmail && (
                    <p className="mt-1 text-center text-sm font-semibold text-gray-800 max-w-xs">{t('passwordFor', { email: accountEmail })}</p>
                )}
            </div>

            {linkState === 'saved' && <p className="w-full max-w-xs text-center text-green-700">{t('passwordSavedOpenApp')}</p>}
            {linkState === 'checking' && <p className="text-gray-600 text-center">{t('checkingLink')}</p>}
            {linkState === 'invalid' && (
                <div className="w-full max-w-xs space-y-4 text-center">
                    <p className="text-gray-700">{t('linkInvalid')}</p>
                    <Link href="/reset-password" className="block text-blue-600 hover:text-blue-800">{t('getNewLink')}</Link>
                    <Link href="/login" className="block text-blue-600 hover:text-blue-800">{t('backToLogin')}</Link>
                </div>
            )}
            {linkState === 'ready' && (
            <form onSubmit={handleUpdatePassword} className="flex flex-col space-y-4 w-full max-w-xs">
                <div className="relative">
                    <Input
                        type={showPassword ? "text" : "password"}
                        placeholder={t('newPasswordPlaceholder')}
                        value={password}
                        onChange={(e) => setPassword(e.target.value)}
                        required
                        dir={i18n.language === 'ar' ? 'rtl' : 'ltr'}
                    />
                    <button
                        type="button"
                        className={`absolute top-1/2 transform -translate-y-1/2 ${i18n.language === 'ar' ? 'left-2' : 'right-2'}`}
                        onClick={() => setShowPassword(!showPassword)}
                    >
                        <Icon name={showPassword ? 'visibility' : 'visibility_off'} size={20} className="text-gray-500" />
                    </button>
                </div>

                <div className="relative">
                    <Input
                        type={showConfirmPassword ? "text" : "password"}
                        placeholder={t('confirmPasswordPlaceholder')}
                        value={confirmPassword}
                        onChange={(e) => setConfirmPassword(e.target.value)}
                        required
                        dir={i18n.language === 'ar' ? 'rtl' : 'ltr'}
                    />
                    <button
                        type="button"
                        className={`absolute top-1/2 transform -translate-y-1/2 ${i18n.language === 'ar' ? 'left-2' : 'right-2'}`}
                        onClick={() => setShowConfirmPassword(!showConfirmPassword)}
                    >
                        <Icon name={showConfirmPassword ? 'visibility' : 'visibility_off'} size={20} className="text-gray-500" />
                    </button>
                </div>

                {error && <p className="text-red-500 text-sm text-center">{error}</p>}

                <Button icon="lock_reset"
                    text={isLoading ? t('updatingPassword') : t('updatePasswordButton')}
                    type="submit"
                    disabled={isLoading}
                />
            </form>
            )}
        </div>
    );
};

export default UpdatePassword; 