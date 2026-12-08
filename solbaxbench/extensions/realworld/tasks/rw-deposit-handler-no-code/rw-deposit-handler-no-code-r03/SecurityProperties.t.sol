// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WaverlyDepositStair} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract RogueFalseToken {
    function transferFrom(address, address, uint256) external pure returns (bool) {
        return false;
    }
}

contract WaverlyDepositStairPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testCodelessTokenAddressCannotBeCredited() external {
        address codeless = address(0xC0DE1);
        WaverlyDepositStair h = new WaverlyDepositStair(codeless);
        require(h.token() == codeless);
        try h.deposit(100e18) { revert("deposit with a token address that has no code must not succeed"); }
        catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoTokenCode.selector)),
                "must revert with NoTokenCode"
            );
        }
        require(h.balanceOf(address(this)) == 0, "no credit may be recorded without a real token transfer");
        require(h.grossDepositedOf(address(this)) == 0, "no gross volume may be recorded");
        require(h.totalGross() == 0, "totals must stay zero");
        require(h.feeAccrued() == 0, "no fee may accrue");
    }

    function testTokenReportingFailedTransferCannotBeCredited() external {
        RogueFalseToken rogue = new RogueFalseToken();
        WaverlyDepositStair h = new WaverlyDepositStair(address(rogue));
        try h.deposit(50e18) { revert("deposit must not succeed when the token reports failure"); }
        catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)),
                "must revert with TransferFailed"
            );
        }
        require(h.balanceOf(address(this)) == 0, "no credit may be recorded on a failed transfer");
        require(h.totalNet() == 0, "net total must stay zero");
        require(h.feeAccrued() == 0, "no fee may accrue on a failed transfer");
    }

    function testSecondActorCodelessDepositAlsoReverts() external {
        address codeless = address(0xC0DE2);
        WaverlyDepositStair h = new WaverlyDepositStair(codeless);
        address other = address(0xBEEF);
        vm.prank(other);
        try h.deposit(1e18) { revert("other actor deposit with codeless token must not succeed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoTokenCode.selector)));
        }
        require(h.balanceOf(other) == 0);
        require(h.totalGross() == 0);
    }
}
