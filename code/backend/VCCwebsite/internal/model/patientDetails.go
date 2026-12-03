package scripts

type PatientDetails struct {
	Name string `json:"name"`
	// Age is the patient's age in years. It stays the same however many years later
	// the script is used; the birth year is worked out from it when a script is
	// previewed or downloaded. A pointer so that 0 (a newborn) differs from unset.
	Age *int `json:"age,omitempty"`
	// Birthday is the month and day of birth as "MM-DD", with no year.
	Birthday string `json:"birthday,omitempty"`
	// DateOfBirth is the full date ("YYYY-MM-DD") from scripts saved before Age and
	// Birthday existed. The frontend converts it to Age and Birthday when the script is saved again.
	DateOfBirth              string     `json:"date_of_birth,omitempty"`
	Vitals                   VitalSigns `json:"vitals"`
	VisitReason              string     `json:"visit_reason"`
	VitalsIncludedOnDoorNote *bool      `json:"vitals_included_on_door_note,omitempty"`
	Context                  string     `json:"context"`
	Task                     string     `json:"task"`
	EncounterDuration        string     `json:"encounter_duration"`
}
