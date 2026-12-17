export function CharmLogo({ size = 38 }: { size?: number }) {
  return (
    <span
      className="relative inline-flex items-center justify-center rounded-[11px] shrink-0 select-none overflow-hidden border border-white/20"
      style={{
        width: size,
        height: size,
        background: "linear-gradient(145deg, #1b1822 0%, #0a090e 100%)",
        boxShadow: "0 4px 18px var(--accent-glow), inset 0 1px 0 rgba(255,255,255,0.22)",
      }}
    >
      <svg
        width={size}
        height={size}
        viewBox="0 0 40 40"
        fill="none"
        xmlns="http://www.w3.org/2000/svg"
        aria-hidden="true"
      >
        <defs>
          <linearGradient id="charmRing" x1="6" y1="6" x2="34" y2="34" gradientUnits="userSpaceOnUse">
            <stop offset="0%" stopColor="var(--accent-2, #ff967d)" />
            <stop offset="55%" stopColor="var(--accent, #ff6b4a)" />
            <stop offset="100%" stopColor="#60b8ff" />
          </linearGradient>
          <radialGradient id="charmCore" cx="50%" cy="45%" r="50%">
            <stop offset="0%" stopColor="#93c5fd" stopOpacity="0.92" />
            <stop offset="48%" stopColor="var(--accent, #ff6b4a)" stopOpacity="0.78" />
            <stop offset="100%" stopColor="#120f1a" stopOpacity="0.98" />
          </radialGradient>
        </defs>

        {/* Machined knurled housing bevel */}
        <circle cx="20" cy="20" r="14.5" stroke="rgba(255,255,255,0.12)" strokeWidth="1" />
        {/* Prism spectral outer lens bezel */}
        <circle cx="20" cy="20" r="12.2" stroke="url(#charmRing)" strokeWidth="2.1" />

        {/* 6-blade mechanical optical iris geometry */}
        <g stroke="rgba(255,255,255,0.34)" strokeWidth="0.95" strokeLinecap="round">
          <line x1="20" y1="8.8" x2="25.2" y2="16.2" />
          <line x1="29.7" y1="14.4" x2="23.2" y2="22.8" />
          <line x1="29.7" y1="25.6" x2="17.8" y2="24.2" />
          <line x1="20" y1="31.2" x2="14.8" y2="23.8" />
          <line x1="10.3" y1="25.6" x2="16.8" y2="17.2" />
          <line x1="10.3" y1="14.4" x2="22.2" y2="15.8" />
        </g>

        {/* Sapphire optical element core */}
        <circle cx="20" cy="20" r="5.3" fill="url(#charmCore)" stroke="rgba(255,255,255,0.45)" strokeWidth="0.7" />
        {/* Dual optical coating reflections */}
        <ellipse cx="18.2" cy="18.1" rx="1.6" ry="0.95" transform="rotate(-32 18.2 18.1)" fill="#ffffff" fillOpacity="0.88" />
        <circle cx="21.9" cy="21.8" r="0.85" fill="#67e8f9" fillOpacity="0.9" />
        {/* Top-right tally / IR indicator jewel */}
        <circle cx="31.5" cy="8.5" r="1.75" fill="var(--accent, #ff6b4a)" />
      </svg>
    </span>
  );
}
