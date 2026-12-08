// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {TideMerkleCapAirdrop} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract TideMerkleCapAirdropPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnlyAdminCanUpdatePerAccountCap() external {
        address token = address(0x1234);
        bytes32 root = keccak256(abi.encodePacked(address(this), uint256(1000)));
        TideMerkleCapAirdrop distributor = new TideMerkleCapAirdrop(token, root, 100);
        address rogue = address(0xB0B);

        vm.prank(rogue);
        try distributor.setPerAccountCap(999999) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }

        require(distributor.perAccountCap() == 100, "cap changed by non-admin");
    }
}
