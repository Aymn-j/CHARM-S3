export function CharmLogo({ size = 36 }: { size?: number }) {
  return (
    <span
      className="relative inline-flex items-center justify-center rounded-[11px] shrink-0 select-none overflow-hidden border border-white/15"
      style={{
        width: size,
        height: size,
        background: "linear-gradient(145deg, #0d1424 0%, #07090f 100%)",
        boxShadow: "0 4px 16px rgba(0, 0, 0, 0.45), inset 0 1px 0 rgba(255,255,255,0.20)",
      }}
    >
      <svg
        width={size}
        height={size}
        viewBox="0 0 1024 1024"
        fill="none"
        xmlns="http://www.w3.org/2000/svg"
        aria-hidden="true"
      >
        <defs>
          <linearGradient id="charmCOuter" x1="0" y1="0" x2="1" y2="1">
            <stop offset="0%" stopColor="#f8fbff" />
            <stop offset="100%" stopColor="#cce4ff" />
          </linearGradient>
          <linearGradient id="charmCInner" x1="0" y1="1" x2="1" y2="0">
            <stop offset="0%" stopColor="#38bdf8" />
            <stop offset="100%" stopColor="#67e8f9" />
          </linearGradient>
        </defs>
        <path
          d="M 726.5 692.0 A 280 280 0 1 1 726.5 332.0"
          stroke="url(#charmCOuter)"
          strokeWidth="78"
          strokeLinecap="round"
        />
        <path
          d="M 592.6 640.9 A 152 152 0 1 1 498.7 360.6"
          stroke="url(#charmCInner)"
          strokeWidth="60"
          strokeLinecap="round"
        />
        <circle cx="512" cy="512" r="24" fill="#f6faff" />
        <circle cx="718" cy="512" r="48" fill="#ff5c3a" />
      </svg>
    </span>
  );
}
