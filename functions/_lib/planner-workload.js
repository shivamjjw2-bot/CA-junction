// Transparent starting budgets, not claims about chapter difficulty or ICAI completion time.
export function baselineWorkloads(chapters,stage){
 const minutes=stage==='revision'?90:240;
 return new Map(chapters.map(c=>[c.id,{minutes,difficulty:'moderate',reason:'Starting budget: '+minutes+' minutes. Adjust to your familiarity and chapter length; this is not an assessed completion time.'}]));
}
