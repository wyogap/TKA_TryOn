"use client";

import AccessGate from "@/components/m/access-gate";
import VirtualPetRoom from "@/components/student/virtualpet/VirtualPetRoom";
import "./sahabat.css";

export default function MobilePet() {
  return (
    <AccessGate feature="GAMIFICATION">
      <div className="m-pet-room">
        <VirtualPetRoom />
      </div>
    </AccessGate>
  );
}
