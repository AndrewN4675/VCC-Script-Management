import { useEffect, useRef, useState } from "react";
import { BIRTHDAY_MONTHS, daysInBirthdayMonth, parseBirthday, toBirthdayValue } from "../utils/patientAge";

// Month and day dropdowns for a patient's birthday. No year: it is worked out from
// the patient's age when a script is previewed or downloaded.
// `value` and onChange use "MM-DD" ("" until both month and day are picked).
const BirthdayPicker = ({ value, onChange, className = "" }) => {
  const parsed = parseBirthday(value);
  // Local, so a month picked before the day stays on screen.
  const [month, setMonth] = useState(parsed?.month || "");
  const [day, setDay] = useState(parsed?.day || "");

  // Follows changes made elsewhere (loading a script, switching versions), but not
  // the "" this picker sends while only one of month/day is picked.
  const lastSent = useRef(value);
  useEffect(() => {
    if (value === lastSent.current) return;
    lastSent.current = value;
    const next = parseBirthday(value);
    setMonth(next?.month || "");
    setDay(next?.day || "");
  }, [value]);

  const pick = (nextMonth, nextDay) => {
    // Feb 30 and the like: move the day back to the last day of the month.
    if (nextMonth && nextDay && nextDay > daysInBirthdayMonth(nextMonth)) {
      nextDay = daysInBirthdayMonth(nextMonth);
    }
    setMonth(nextMonth);
    setDay(nextDay);
    lastSent.current = toBirthdayValue(nextMonth, nextDay);
    onChange(lastSent.current);
  };

  const dayCount = month ? daysInBirthdayMonth(month) : 31;

  return (
    <div className="flex gap-2">
      <select
        className={className}
        value={month}
        onChange={(e) => pick(Number(e.target.value) || "", day)}
        aria-label="Birthday month"
      >
        <option value="">Month</option>
        {BIRTHDAY_MONTHS.map((name, idx) => (
          <option key={name} value={idx + 1}>
            {name}
          </option>
        ))}
      </select>
      <select
        className={className}
        value={day}
        onChange={(e) => pick(month, Number(e.target.value) || "")}
        aria-label="Birthday day"
      >
        <option value="">Day</option>
        {Array.from({ length: dayCount }, (_, idx) => idx + 1).map((d) => (
          <option key={d} value={d}>
            {String(d).padStart(2, "0")}
          </option>
        ))}
      </select>
    </div>
  );
};

export default BirthdayPicker;
