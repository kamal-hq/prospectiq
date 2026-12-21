export type TicketTier = "HIGH" | "MEDIUM";

export interface EvergreenNiche {
  name: string;
  vertical: string;
  source_vertical: string;
  ticket_tier: TicketTier;
}

export interface FreshTargetSuggestion {
  city: string;
  industry: string;
  vertical: string;
  ticket_tier: TicketTier;
}

export const NICHE_VERTICALS: string[] = [
  "Home Services & Trades",
  "Construction & Remodeling",
  "Landscaping & Outdoor",
  "Automotive & Marine",
  "Medical, Dental & Wellness",
  "Legal, Financial & B2B",
  "Real Estate & Property",
  "Commercial & Facility Services",
  "Beauty, Fitness & Local Events",
];

export const US_CITIES: string[] = [
  "Houston, TX",
  "Austin, TX",
  "Dallas, TX",
  "San Antonio, TX",
  "Phoenix, AZ",
  "Denver, CO",
  "Tampa, FL",
  "Orlando, FL",
  "Miami, FL",
  "Atlanta, GA",
  "Charlotte, NC",
  "Nashville, TN",
  "Raleigh, NC",
  "Jacksonville, FL",
  "Columbus, OH",
  "Indianapolis, IN",
  "Kansas City, MO",
  "Las Vegas, NV",
  "Salt Lake City, UT",
  "Portland, OR",
];

export const EUROPE_CITIES: string[] = [
  "London, UK",
  "Manchester, UK",
  "Birmingham, UK",
  "Edinburgh, UK",
  "Bristol, UK",
  "Dublin, Ireland",
  "Amsterdam, Netherlands",
  "Rotterdam, Netherlands",
  "Berlin, Germany",
  "Munich, Germany",
  "Hamburg, Germany",
  "Frankfurt, Germany",
  "Paris, France",
  "Lyon, France",
  "Madrid, Spain",
  "Barcelona, Spain",
  "Milan, Italy",
  "Rome, Italy",
  "Zurich, Switzerland",
  "Vienna, Austria",
  "Stockholm, Sweden",
  "Copenhagen, Denmark",
  "Brussels, Belgium",
  "Lisbon, Portugal",
];

export const CITY_REGIONS: Record<"US" | "UK & Europe", string[]> = {
  US: US_CITIES,
  "UK & Europe": EUROPE_CITIES,
};

function interleaveMarkets(usCities: string[], euCities: string[]): string[] {
  const out: string[] = [];
  const maxLen = Math.max(usCities.length, euCities.length);
  for (let i = 0; i < maxLen; i += 1) {
    if (i < usCities.length) out.push(usCities[i]);
    if (i < euCities.length) out.push(euCities[i]);
  }
  return out;
}

export const SUGGESTED_CITIES: string[] = interleaveMarkets(US_CITIES, EUROPE_CITIES);

/**
 * Curated Evergreen Niches Bank derived from `Evergreen Niches.xlsx` (Sheet1:
 * "2000 Business Niches Ideas"). Excludes consumer/affiliate topics in Sheet2,
 * wholesale manufacturers, and non-SMB categories.
 */
export const EVERGREEN_NICHES: EvergreenNiche[] = [
  // Home Services & Trades
  { name: "Plumbing", vertical: "Home Services & Trades", source_vertical: "Home & Garden", ticket_tier: "HIGH" },
  { name: "HVAC", vertical: "Home Services & Trades", source_vertical: "Home & Garden", ticket_tier: "HIGH" },
  { name: "Air Conditioning Repair", vertical: "Home Services & Trades", source_vertical: "Home & Garden", ticket_tier: "HIGH" },
  { name: "Air Duct Cleaning", vertical: "Home Services & Trades", source_vertical: "Home & Garden", ticket_tier: "MEDIUM" },
  { name: "Electricians", vertical: "Home Services & Trades", source_vertical: "Construction & Contractors", ticket_tier: "HIGH" },
  { name: "Appliance Repair", vertical: "Home Services & Trades", source_vertical: "Home & Garden", ticket_tier: "MEDIUM" },
  { name: "Garage Door Repair", vertical: "Home Services & Trades", source_vertical: "Home & Garden", ticket_tier: "HIGH" },
  { name: "Drain Cleaning", vertical: "Home Services & Trades", source_vertical: "Home & Garden", ticket_tier: "MEDIUM" },
  { name: "Water Heater Repair", vertical: "Home Services & Trades", source_vertical: "Home & Garden", ticket_tier: "HIGH" },
  { name: "Water Damage Restoration", vertical: "Home Services & Trades", source_vertical: "Home & Garden", ticket_tier: "HIGH" },
  { name: "Mold Removal", vertical: "Home Services & Trades", source_vertical: "Business & Professional Services", ticket_tier: "HIGH" },
  { name: "Pest Control", vertical: "Home Services & Trades", source_vertical: "Home & Garden", ticket_tier: "MEDIUM" },
  { name: "Locksmiths", vertical: "Home Services & Trades", source_vertical: "Home & Garden", ticket_tier: "MEDIUM" },
  { name: "Chimney Cleaning Services", vertical: "Home Services & Trades", source_vertical: "Home & Garden", ticket_tier: "MEDIUM" },
  { name: "Carpet Cleaners", vertical: "Home Services & Trades", source_vertical: "Home & Garden", ticket_tier: "MEDIUM" },
  { name: "House Cleaning", vertical: "Home Services & Trades", source_vertical: "Home & Garden", ticket_tier: "MEDIUM" },
  { name: "Window Cleaning", vertical: "Home Services & Trades", source_vertical: "Home & Garden", ticket_tier: "MEDIUM" },
  { name: "Pressure Cleaning", vertical: "Home Services & Trades", source_vertical: "Business & Professional Services", ticket_tier: "MEDIUM" },
  { name: "Home Security Systems", vertical: "Home Services & Trades", source_vertical: "Home & Garden", ticket_tier: "HIGH" },
  { name: "Handyman", vertical: "Home Services & Trades", source_vertical: "Home & Garden", ticket_tier: "MEDIUM" },
  { name: "Septic Tanks Cleaning", vertical: "Home Services & Trades", source_vertical: "Construction & Contractors", ticket_tier: "HIGH" },
  { name: "Water Well Drilling & Service", vertical: "Home Services & Trades", source_vertical: "Construction & Contractors", ticket_tier: "HIGH" },

  // Construction & Remodeling
  { name: "Roofing", vertical: "Construction & Remodeling", source_vertical: "Construction & Contractors", ticket_tier: "HIGH" },
  { name: "Kitchen Remodeling", vertical: "Construction & Remodeling", source_vertical: "Home & Garden", ticket_tier: "HIGH" },
  { name: "Bathroom Remodeling", vertical: "Construction & Remodeling", source_vertical: "Construction & Contractors", ticket_tier: "HIGH" },
  { name: "Building Contractors", vertical: "Construction & Remodeling", source_vertical: "Construction & Contractors", ticket_tier: "HIGH" },
  { name: "Concrete Contractors", vertical: "Construction & Remodeling", source_vertical: "Construction & Contractors", ticket_tier: "HIGH" },
  { name: "Foundation Services", vertical: "Construction & Remodeling", source_vertical: "Construction & Contractors", ticket_tier: "HIGH" },
  { name: "Flooring Contractors", vertical: "Construction & Remodeling", source_vertical: "Construction & Contractors", ticket_tier: "HIGH" },
  { name: "Custom Kitchen Cabinets", vertical: "Construction & Remodeling", source_vertical: "Construction & Contractors", ticket_tier: "HIGH" },
  { name: "Granite Countertops", vertical: "Construction & Remodeling", source_vertical: "Home & Garden", ticket_tier: "HIGH" },
  { name: "Siding Contractors", vertical: "Construction & Remodeling", source_vertical: "Construction & Contractors", ticket_tier: "HIGH" },
  { name: "Window Installation", vertical: "Construction & Remodeling", source_vertical: "Construction & Contractors", ticket_tier: "HIGH" },
  { name: "Drywall Contractors", vertical: "Construction & Remodeling", source_vertical: "Construction & Contractors", ticket_tier: "MEDIUM" },
  { name: "Painters", vertical: "Construction & Remodeling", source_vertical: "Construction & Contractors", ticket_tier: "MEDIUM" },
  { name: "Masonry Contractors", vertical: "Construction & Remodeling", source_vertical: "Construction & Contractors", ticket_tier: "HIGH" },
  { name: "Paving Contractors", vertical: "Construction & Remodeling", source_vertical: "Construction & Contractors", ticket_tier: "HIGH" },
  { name: "Excavation Contractors", vertical: "Construction & Remodeling", source_vertical: "Construction & Contractors", ticket_tier: "HIGH" },
  { name: "Basement Waterproofing", vertical: "Construction & Remodeling", source_vertical: "Construction & Contractors", ticket_tier: "HIGH" },
  { name: "Gutter & Downspout Cleaning & Repair", vertical: "Construction & Remodeling", source_vertical: "Home & Garden", ticket_tier: "MEDIUM" },
  { name: "Solar Panel Installation", vertical: "Construction & Remodeling", source_vertical: "Business & Professional Services", ticket_tier: "HIGH" },
  { name: "Interior Decorators", vertical: "Construction & Remodeling", source_vertical: "Home & Garden", ticket_tier: "HIGH" },

  // Landscaping & Outdoor
  { name: "Landscaping", vertical: "Landscaping & Outdoor", source_vertical: "Home & Garden", ticket_tier: "HIGH" },
  { name: "Landscape Designers", vertical: "Landscaping & Outdoor", source_vertical: "Home & Garden", ticket_tier: "HIGH" },
  { name: "Lawn Mowing Services", vertical: "Landscaping & Outdoor", source_vertical: "Home & Garden", ticket_tier: "MEDIUM" },
  { name: "Tree Removal", vertical: "Landscaping & Outdoor", source_vertical: "Home & Garden", ticket_tier: "HIGH" },
  { name: "Tree Trimming Services", vertical: "Landscaping & Outdoor", source_vertical: "Home & Garden", ticket_tier: "HIGH" },
  { name: "Arborists", vertical: "Landscaping & Outdoor", source_vertical: "Home & Garden", ticket_tier: "HIGH" },
  { name: "Fencing", vertical: "Landscaping & Outdoor", source_vertical: "Home & Garden", ticket_tier: "HIGH" },
  { name: "Gate & Fence Repair", vertical: "Landscaping & Outdoor", source_vertical: "Home & Garden", ticket_tier: "MEDIUM" },
  { name: "Swimming Pool Contractors", vertical: "Landscaping & Outdoor", source_vertical: "Home & Garden", ticket_tier: "HIGH" },
  { name: "Pool Service", vertical: "Landscaping & Outdoor", source_vertical: "Home & Garden", ticket_tier: "MEDIUM" },
  { name: "Lawn & Garden Sprinklers Installation & Service", vertical: "Landscaping & Outdoor", source_vertical: "Home & Garden", ticket_tier: "HIGH" },
  { name: "Deck Designers & Builders", vertical: "Landscaping & Outdoor", source_vertical: "Construction & Contractors", ticket_tier: "HIGH" },
  { name: "Patio Builders", vertical: "Landscaping & Outdoor", source_vertical: "Construction & Contractors", ticket_tier: "HIGH" },
  { name: "Outdoor Lighting", vertical: "Landscaping & Outdoor", source_vertical: "Home & Garden", ticket_tier: "HIGH" },
  { name: "Awnings, Canopies, & Shade Structures", vertical: "Landscaping & Outdoor", source_vertical: "Home & Garden", ticket_tier: "HIGH" },
  { name: "Snow Removal", vertical: "Landscaping & Outdoor", source_vertical: "Travel & Transportation", ticket_tier: "MEDIUM" },

  // Automotive & Marine
  { name: "Auto Detailing", vertical: "Automotive & Marine", source_vertical: "Automotive", ticket_tier: "MEDIUM" },
  { name: "Auto Repair Shops", vertical: "Automotive & Marine", source_vertical: "Automotive", ticket_tier: "HIGH" },
  { name: "Auto Body Shops", vertical: "Automotive & Marine", source_vertical: "Automotive", ticket_tier: "HIGH" },
  { name: "Transmission Shops", vertical: "Automotive & Marine", source_vertical: "Automotive", ticket_tier: "HIGH" },
  { name: "Brake Repair", vertical: "Automotive & Marine", source_vertical: "Automotive", ticket_tier: "MEDIUM" },
  { name: "Auto AC Repair", vertical: "Automotive & Marine", source_vertical: "Automotive", ticket_tier: "MEDIUM" },
  { name: "Auto Electrical Repair", vertical: "Automotive & Marine", source_vertical: "Automotive", ticket_tier: "MEDIUM" },
  { name: "Tire Dealers", vertical: "Automotive & Marine", source_vertical: "Automotive", ticket_tier: "MEDIUM" },
  { name: "Wheel Alignment", vertical: "Automotive & Marine", source_vertical: "Automotive", ticket_tier: "MEDIUM" },
  { name: "Windshield Replacement", vertical: "Automotive & Marine", source_vertical: "Automotive", ticket_tier: "MEDIUM" },
  { name: "Window Tinting", vertical: "Automotive & Marine", source_vertical: "Automotive", ticket_tier: "MEDIUM" },
  { name: "Towing Service", vertical: "Automotive & Marine", source_vertical: "Automotive", ticket_tier: "MEDIUM" },
  { name: "Motorcycle Repair", vertical: "Automotive & Marine", source_vertical: "Automotive", ticket_tier: "MEDIUM" },
  { name: "Truck Repair", vertical: "Automotive & Marine", source_vertical: "Automotive", ticket_tier: "HIGH" },
  { name: "Auto Upholstery", vertical: "Automotive & Marine", source_vertical: "Automotive", ticket_tier: "MEDIUM" },
  { name: "RV & Camper Rental", vertical: "Automotive & Marine", source_vertical: "Sports & Recreation", ticket_tier: "HIGH" },
  { name: "Boat & Yacht Charters, Rental, & Leasing", vertical: "Automotive & Marine", source_vertical: "Sports & Recreation", ticket_tier: "HIGH" },
  { name: "Limousine Service", vertical: "Automotive & Marine", source_vertical: "Automotive", ticket_tier: "HIGH" },

  // Medical, Dental & Wellness
  { name: "Dentists", vertical: "Medical, Dental & Wellness", source_vertical: "Health & Medicine", ticket_tier: "HIGH" },
  { name: "Cosmetic Dentists", vertical: "Medical, Dental & Wellness", source_vertical: "Health & Medicine", ticket_tier: "HIGH" },
  { name: "Dental Implant Dentists", vertical: "Medical, Dental & Wellness", source_vertical: "Health & Medicine", ticket_tier: "HIGH" },
  { name: "Orthodontics Dentists", vertical: "Medical, Dental & Wellness", source_vertical: "Health & Medicine", ticket_tier: "HIGH" },
  { name: "Chiropractors", vertical: "Medical, Dental & Wellness", source_vertical: "Health & Medicine", ticket_tier: "HIGH" },
  { name: "Physical Therapy", vertical: "Medical, Dental & Wellness", source_vertical: "Health & Medicine", ticket_tier: "HIGH" },
  { name: "Optometrists", vertical: "Medical, Dental & Wellness", source_vertical: "Health & Medicine", ticket_tier: "HIGH" },
  { name: "Dermatology Physicians & Surgeons", vertical: "Medical, Dental & Wellness", source_vertical: "Health & Medicine", ticket_tier: "HIGH" },
  { name: "Plastic Surgery", vertical: "Medical, Dental & Wellness", source_vertical: "Health & Medicine", ticket_tier: "HIGH" },
  { name: "Acupuncture & Acupressure", vertical: "Medical, Dental & Wellness", source_vertical: "Health & Medicine", ticket_tier: "MEDIUM" },
  { name: "Audiologists", vertical: "Medical, Dental & Wellness", source_vertical: "Health & Medicine", ticket_tier: "HIGH" },
  { name: "Podiatry Physicians & Surgeons", vertical: "Medical, Dental & Wellness", source_vertical: "Health & Medicine", ticket_tier: "HIGH" },
  { name: "Veterinarians", vertical: "Medical, Dental & Wellness", source_vertical: "Health & Medicine", ticket_tier: "HIGH" },
  { name: "Animal Hospitals", vertical: "Medical, Dental & Wellness", source_vertical: "Health & Medicine", ticket_tier: "HIGH" },
  { name: "Pet Grooming & Boarding", vertical: "Medical, Dental & Wellness", source_vertical: "Home & Garden", ticket_tier: "MEDIUM" },
  { name: "Home Health Care", vertical: "Medical, Dental & Wellness", source_vertical: "Health & Medicine", ticket_tier: "HIGH" },
  { name: "Elder Care", vertical: "Medical, Dental & Wellness", source_vertical: "Health & Medicine", ticket_tier: "HIGH" },
  { name: "Urgent Care Centers", vertical: "Medical, Dental & Wellness", source_vertical: "Community & Government", ticket_tier: "HIGH" },
  { name: "Mental Health Clinics", vertical: "Medical, Dental & Wellness", source_vertical: "Health & Medicine", ticket_tier: "HIGH" },
  { name: "Weight Loss & Control Consultants", vertical: "Medical, Dental & Wellness", source_vertical: "Health & Medicine", ticket_tier: "MEDIUM" },
  { name: "Laser Vision Correction", vertical: "Medical, Dental & Wellness", source_vertical: "Health & Medicine", ticket_tier: "HIGH" },
  { name: "Medical Billing Services", vertical: "Medical, Dental & Wellness", source_vertical: "Health & Medicine", ticket_tier: "HIGH" },

  // Legal, Financial & B2B
  { name: "Business Consultants", vertical: "Legal, Financial & B2B", source_vertical: "Business & Professional Services", ticket_tier: "HIGH" },
  { name: "Management Consulting", vertical: "Legal, Financial & B2B", source_vertical: "Business & Professional Services", ticket_tier: "HIGH" },
  { name: "Marketing Consultants", vertical: "Legal, Financial & B2B", source_vertical: "Business & Professional Services", ticket_tier: "HIGH" },
  { name: "Advertising Agencies", vertical: "Legal, Financial & B2B", source_vertical: "Business & Professional Services", ticket_tier: "HIGH" },
  { name: "Staffing Agencies", vertical: "Legal, Financial & B2B", source_vertical: "Business & Professional Services", ticket_tier: "HIGH" },
  { name: "Recruiters", vertical: "Legal, Financial & B2B", source_vertical: "Business & Professional Services", ticket_tier: "HIGH" },
  { name: "Divorce Counseling & Mediation", vertical: "Legal, Financial & B2B", source_vertical: "Community & Government", ticket_tier: "HIGH" },
  { name: "Real Estate Attorneys", vertical: "Legal, Financial & B2B", source_vertical: "Real Estate", ticket_tier: "HIGH" },
  { name: "Architects", vertical: "Legal, Financial & B2B", source_vertical: "Construction & Contractors", ticket_tier: "HIGH" },
  { name: "Civil Engineers", vertical: "Legal, Financial & B2B", source_vertical: "Business & Professional Services", ticket_tier: "HIGH" },
  { name: "Structural Engineers", vertical: "Legal, Financial & B2B", source_vertical: "Business & Professional Services", ticket_tier: "HIGH" },
  { name: "Land Surveyors", vertical: "Legal, Financial & B2B", source_vertical: "Business & Professional Services", ticket_tier: "HIGH" },
  { name: "Information Technology Services", vertical: "Legal, Financial & B2B", source_vertical: "Computers & Electronics", ticket_tier: "HIGH" },
  { name: "Computer Security", vertical: "Legal, Financial & B2B", source_vertical: "Computers & Electronics", ticket_tier: "HIGH" },
  { name: "Computer Repair", vertical: "Legal, Financial & B2B", source_vertical: "Computers & Electronics", ticket_tier: "MEDIUM" },
  { name: "Network Consultants", vertical: "Legal, Financial & B2B", source_vertical: "Computers & Electronics", ticket_tier: "HIGH" },
  { name: "Private Investigators", vertical: "Legal, Financial & B2B", source_vertical: "Business & Professional Services", ticket_tier: "HIGH" },
  { name: "Custom Signs", vertical: "Legal, Financial & B2B", source_vertical: "Business & Professional Services", ticket_tier: "HIGH" },
  { name: "Commercial Printer", vertical: "Legal, Financial & B2B", source_vertical: "Business & Professional Services", ticket_tier: "MEDIUM" },
  { name: "Screen Printing", vertical: "Legal, Financial & B2B", source_vertical: "Business & Professional Services", ticket_tier: "MEDIUM" },

  // Real Estate & Property
  { name: "Real Estate Agencies & Brokerage", vertical: "Real Estate & Property", source_vertical: "Real Estate", ticket_tier: "HIGH" },
  { name: "Real Estate Agents", vertical: "Real Estate & Property", source_vertical: "Real Estate", ticket_tier: "HIGH" },
  { name: "Real Estate Appraisers", vertical: "Real Estate & Property", source_vertical: "Real Estate", ticket_tier: "HIGH" },
  { name: "Real Estate Commercial & Industrial", vertical: "Real Estate & Property", source_vertical: "Real Estate", ticket_tier: "HIGH" },
  { name: "Real Estate Inspection Services", vertical: "Real Estate & Property", source_vertical: "Real Estate", ticket_tier: "HIGH" },
  { name: "Home Inspections", vertical: "Real Estate & Property", source_vertical: "Construction & Contractors", ticket_tier: "HIGH" },
  { name: "Real Estate Rental & Leasing", vertical: "Real Estate & Property", source_vertical: "Real Estate", ticket_tier: "HIGH" },
  { name: "Apartment Rental Agencies", vertical: "Real Estate & Property", source_vertical: "Real Estate", ticket_tier: "HIGH" },
  { name: "Title Insurance", vertical: "Real Estate & Property", source_vertical: "Real Estate", ticket_tier: "HIGH" },
  { name: "Movers", vertical: "Real Estate & Property", source_vertical: "Travel & Transportation", ticket_tier: "HIGH" },
  { name: "Full Service Moving & Storage", vertical: "Real Estate & Property", source_vertical: "Travel & Transportation", ticket_tier: "HIGH" },
  { name: "Self Storage", vertical: "Real Estate & Property", source_vertical: "Travel & Transportation", ticket_tier: "HIGH" },
  { name: "Retirement Communities & Homes", vertical: "Real Estate & Property", source_vertical: "Community & Government", ticket_tier: "HIGH" },
  { name: "Closet Design & Remodeling", vertical: "Real Estate & Property", source_vertical: "Construction & Contractors", ticket_tier: "HIGH" },
  { name: "Interior Plants Design & Maintenance", vertical: "Real Estate & Property", source_vertical: "Home & Garden", ticket_tier: "MEDIUM" },
  { name: "Furniture Refinishing & Repair", vertical: "Real Estate & Property", source_vertical: "Home & Garden", ticket_tier: "MEDIUM" },

  // Commercial & Facility Services
  { name: "Janitorial Services", vertical: "Commercial & Facility Services", source_vertical: "Business & Professional Services", ticket_tier: "HIGH" },
  { name: "Office Cleaning", vertical: "Commercial & Facility Services", source_vertical: "Business & Professional Services", ticket_tier: "HIGH" },
  { name: "Commercial Air Conditioning", vertical: "Commercial & Facility Services", source_vertical: "Construction & Contractors", ticket_tier: "HIGH" },
  { name: "Dumpster Rental", vertical: "Commercial & Facility Services", source_vertical: "Business & Professional Services", ticket_tier: "HIGH" },
  { name: "Junk Removal", vertical: "Commercial & Facility Services", source_vertical: "Business & Professional Services", ticket_tier: "HIGH" },
  { name: "Waste Management", vertical: "Commercial & Facility Services", source_vertical: "Business & Professional Services", ticket_tier: "HIGH" },
  { name: "Fire Alarm Systems", vertical: "Commercial & Facility Services", source_vertical: "Business & Professional Services", ticket_tier: "HIGH" },
  { name: "Security Guards", vertical: "Commercial & Facility Services", source_vertical: "Business & Professional Services", ticket_tier: "HIGH" },
  { name: "Surveillance Cameras", vertical: "Commercial & Facility Services", source_vertical: "Business & Professional Services", ticket_tier: "HIGH" },
  { name: "Access Control Systems", vertical: "Commercial & Facility Services", source_vertical: "Business & Professional Services", ticket_tier: "HIGH" },
  { name: "Environmental Remediation", vertical: "Commercial & Facility Services", source_vertical: "Business & Professional Services", ticket_tier: "HIGH" },
  { name: "Asbestos Removal", vertical: "Commercial & Facility Services", source_vertical: "Business & Professional Services", ticket_tier: "HIGH" },
  { name: "Welding Contractors", vertical: "Commercial & Facility Services", source_vertical: "Industry & Agriculture", ticket_tier: "HIGH" },
  { name: "Machine Shops", vertical: "Commercial & Facility Services", source_vertical: "Industry & Agriculture", ticket_tier: "HIGH" },
  { name: "CNC Machining, Turning, & Milling Shops", vertical: "Commercial & Facility Services", source_vertical: "Industry & Agriculture", ticket_tier: "HIGH" },
  { name: "Courier & Delivery Services Commercial & Industrial", vertical: "Commercial & Facility Services", source_vertical: "Travel & Transportation", ticket_tier: "MEDIUM" },
  { name: "Trucking Companies", vertical: "Commercial & Facility Services", source_vertical: "Travel & Transportation", ticket_tier: "HIGH" },
  { name: "Warehouses & Warehousing", vertical: "Commercial & Facility Services", source_vertical: "Travel & Transportation", ticket_tier: "HIGH" },

  // Beauty, Fitness & Local Events
  { name: "Beauty Salons", vertical: "Beauty, Fitness & Local Events", source_vertical: "Personal Care & Services", ticket_tier: "MEDIUM" },
  { name: "Barbers", "vertical": "Beauty, Fitness & Local Events", source_vertical: "Personal Care & Services", ticket_tier: "MEDIUM" },
  { name: "Day Spas", vertical: "Beauty, Fitness & Local Events", source_vertical: "Personal Care & Services", ticket_tier: "HIGH" },
  { name: "Laser Hair Removal", vertical: "Beauty, Fitness & Local Events", source_vertical: "Personal Care & Services", ticket_tier: "HIGH" },
  { name: "Licensed Massage Therapists", vertical: "Beauty, Fitness & Local Events", source_vertical: "Personal Care & Services", ticket_tier: "MEDIUM" },
  { name: "Permanent Make Up", vertical: "Beauty, Fitness & Local Events", source_vertical: "Personal Care & Services", ticket_tier: "MEDIUM" },
  { name: "Facial Treatments", vertical: "Beauty, Fitness & Local Events", source_vertical: "Personal Care & Services", ticket_tier: "MEDIUM" },
  { name: "Tattoos", vertical: "Beauty, Fitness & Local Events", source_vertical: "Personal Care & Services", ticket_tier: "MEDIUM" },
  { name: "Personal Trainers", vertical: "Beauty, Fitness & Local Events", source_vertical: "Personal Care & Services", ticket_tier: "MEDIUM" },
  { name: "Health Clubs", vertical: "Beauty, Fitness & Local Events", source_vertical: "Personal Care & Services", ticket_tier: "HIGH" },
  { name: "Martial Arts Instruction", vertical: "Beauty, Fitness & Local Events", source_vertical: "Sports & Recreation", ticket_tier: "MEDIUM" },
  { name: "Dance Studios", vertical: "Beauty, Fitness & Local Events", source_vertical: "Education", ticket_tier: "MEDIUM" },
  { name: "Tutoring", vertical: "Beauty, Fitness & Local Events", source_vertical: "Education", ticket_tier: "MEDIUM" },
  { name: "Child Care Centers", vertical: "Beauty, Fitness & Local Events", source_vertical: "Community & Government", ticket_tier: "HIGH" },
  { name: "Caterers", vertical: "Beauty, Fitness & Local Events", source_vertical: "Food & Dining", ticket_tier: "HIGH" },
  { name: "Wedding Caterers", vertical: "Beauty, Fitness & Local Events", source_vertical: "Food & Dining", ticket_tier: "HIGH" },
  { name: "Event Planning", vertical: "Beauty, Fitness & Local Events", source_vertical: "Arts & Entertainment", ticket_tier: "HIGH" },
  { name: "Wedding Photography", vertical: "Beauty, Fitness & Local Events", source_vertical: "Arts & Entertainment", ticket_tier: "HIGH" },
  { name: "Video Production Services", vertical: "Beauty, Fitness & Local Events", source_vertical: "Arts & Entertainment", ticket_tier: "HIGH" },
  { name: "Dry Cleaners", vertical: "Beauty, Fitness & Local Events", source_vertical: "Clothing & Accessories", ticket_tier: "MEDIUM" },
];

function interleaveByVertical(niches: EvergreenNiche[]): EvergreenNiche[] {
  const buckets = new Map<string, EvergreenNiche[]>();
  const order: string[] = [];
  for (const item of niches) {
    if (!buckets.has(item.vertical)) {
      buckets.set(item.vertical, []);
      order.push(item.vertical);
    }
    buckets.get(item.vertical)!.push(item);
  }
  const out: EvergreenNiche[] = [];
  let idx = 0;
  while (true) {
    let added = false;
    for (const v of order) {
      const bucket = buckets.get(v)!;
      if (idx < bucket.length) {
        out.push(bucket[idx]);
        added = true;
      }
    }
    if (!added) break;
    idx += 1;
  }
  return out;
}

export function suggestFreshPairs(
  existingPairs: Array<{ city: string; industry: string }>,
  cities: string[] = SUGGESTED_CITIES,
  limit = 10,
  vertical?: string,
): FreshTargetSuggestion[] {
  const seen = new Set(
    existingPairs.map(
      (p) => `${p.city.trim().toLowerCase()}||${p.industry.trim().toLowerCase()}`,
    ),
  );
  const cleanCities = cities.map((c) => c.trim()).filter(Boolean);
  if (!cleanCities.length || limit <= 0) return [];

  const pool =
    vertical && vertical.toLowerCase() !== "all"
      ? EVERGREEN_NICHES.filter((n) => n.vertical.toLowerCase() === vertical.toLowerCase())
      : EVERGREEN_NICHES;

  const highTier = interleaveByVertical(pool.filter((n) => n.ticket_tier === "HIGH"));
  const mediumTier = interleaveByVertical(pool.filter((n) => n.ticket_tier !== "HIGH"));

  const out: FreshTargetSuggestion[] = [];
  const cCount = cleanCities.length;
  for (const tierNiches of [highTier, mediumTier]) {
    const nCount = tierNiches.length;
    if (!nCount) continue;
    for (let roundShift = 0; roundShift < cCount; roundShift += 1) {
      for (let step = 0; step < nCount; step += 1) {
        const niche = tierNiches[step];
        const city = cleanCities[(step + roundShift) % cCount];
        const key = `${city.toLowerCase()}||${niche.name.toLowerCase()}`;
        if (seen.has(key)) continue;
        seen.add(key);
        out.push({
          city,
          industry: niche.name,
          vertical: niche.vertical,
          ticket_tier: niche.ticket_tier,
        });
        if (out.length >= limit) return out;
      }
    }
  }
  return out;
}
