import "./globals.css";
import "./glass.css";
import "./glass-theme.css";
import { AuthProvider } from "../lib/auth";
import { APP_NAME } from "../lib/config";

export const metadata = {
  title: APP_NAME,
  description: `${APP_NAME} Operations`,
};

// Light is the default, as in the portal design; a saved choice from the theme button is applied before paint.
const THEME_SCRIPT = `try{var t=localStorage.getItem("omni-theme");if(t==="dark")document.documentElement.dataset.theme="dark"}catch(e){}`;

export default function RootLayout({ children }) {
  return (
    <html lang="en" suppressHydrationWarning>
      <head>
        <link rel="preconnect" href="https://fonts.googleapis.com" />
        <link rel="preconnect" href="https://fonts.gstatic.com" crossOrigin="" />
        <link href="https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;700&family=Space+Grotesk:wght@500;600;700&display=swap" rel="stylesheet" />
        <script dangerouslySetInnerHTML={{ __html: THEME_SCRIPT }} />
      </head>
      <body>
        <AuthProvider>{children}</AuthProvider>
      </body>
    </html>
  );
}
