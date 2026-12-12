import "./globals.css";

export const metadata = {
  title: "OmniSpace",
  description: "OmniSpace Operations",
};

export default function RootLayout({ children }) {
  return (
    <html lang="en">
      <body>{children}</body>
    </html>
  );
}
