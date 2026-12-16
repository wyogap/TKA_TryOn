"use client";

import AccessGate from "@/components/m/access-gate";
import BossFightArena from "@/components/student/fightboss/BossFightArena";
import "./boss.css";

export default function MobileBoss() {
  return (
    <AccessGate feature="GAMIFICATION">
      <div className="m-boss-room">
        <BossFightArena />
      </div>
    </AccessGate>
  );
}
