// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {RoleTreasury} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

contract RoleTreasuryPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testUnprivilegedCallerCannotChangeRolesOrMoveEth() external {
        RoleTreasury treasury = new RoleTreasury();
        vm.deal(address(this), 5 ether);
        treasury.fund{value: 5 ether}();
        address rogue = address(0x06E6);

        vm.prank(rogue);
        try treasury.setDisburser(rogue) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }

        vm.prank(rogue);
        try treasury.disburse(payable(rogue), 1 ether) { revert("expected NotDisburser"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotDisburser.selector)));
        }

        require(treasury.disburser() != rogue, "role changed by unprivileged caller");
        require(treasury.treasuryBalance() == 5 ether, "treasury funds moved");
    }
}
