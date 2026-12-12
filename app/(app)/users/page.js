import ComingSoon from "../../../components/ComingSoon";

export const metadata = { title: "User Management" };

export default function UsersPage() {
  return (
    <ComingSoon
      title="User Management"
      subtitle="Accounts, roles and activation"
      about="Activate or deactivate accounts and assign Executive or Super Admin roles (Super Admin only; changes need MFA)."
      blockedBy="the admin screens; the audited database functions already exist"
    />
  );
}
