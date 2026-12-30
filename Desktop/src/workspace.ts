export function nextStep(device: boolean, account: boolean) {
  return !device ? 0 : !account ? 1 : 2;
}

export function singleIPA(files: string[]) {
  return files.length === 1 && /\.ipa$/i.test(files[0]) ? files[0] : null;
}

export function deviceChanged(ids: number[], devices: {id:number}[]) {
  return ids.length !== devices.length || devices.some(d => !ids.includes(d.id));
}
