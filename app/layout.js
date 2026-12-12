import "./globals.css";
import { AuthProvider } from "../lib/auth";
import { APP_NAME } from "../lib/config";

export const metadata = {
  title: APP_NAME,
  description: `${APP_NAME} Operations`,
};

export default function RootLayout({ children }) {
  return (
    <html lang="en">
      <body>
        <AuthProvider>{children}</AuthProvider>
      </body>
    </html>
  );
}
