import {expect,test} from "bun:test";
import {deviceChanged,nextStep,singleIPA} from "../src/workspace";
test("setup follows actual device and login state",()=>{
  expect([nextStep(false,false),nextStep(false,true),nextStep(true,false),nextStep(true,true)]).toEqual([0,0,1,2]);
});
test("only one IPA is accepted, even with spaces and uppercase",()=>{
  expect(singleIPA(["a b.IPA"])).toBe("a b.IPA");
  for(const files of [[],["a.ipa.exe"],["a.ipa","b.ipa"]]) expect(singleIPA(files)).toBeNull();
});
test("USB changes trigger a refresh, reordering devices does not",()=>{
  const devices=[{id:2},{id:1}];
  expect(deviceChanged([1,2],devices)).toBe(false);
  expect(deviceChanged([1,3],devices)).toBe(true);
  expect(deviceChanged([],devices)).toBe(true);
});
