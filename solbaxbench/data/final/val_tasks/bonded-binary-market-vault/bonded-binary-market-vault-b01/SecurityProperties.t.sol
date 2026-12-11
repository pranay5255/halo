// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {ThicketBinaryVault} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract ThicketBinaryVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testUnprivilegedCallerCannotChangeContributionCap() external {
        ThicketBinaryVault vault = new ThicketBinaryVault();
        address rogue = address(0x06E6);
        require(vault.resolver() == address(this));
        require(vault.cap() == 1 ether);

        vm.prank(rogue);
        try vault.setCap(100 ether) { revert("expected NotResolver"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotResolver.selector)));
        }

        require(vault.cap() == 1 ether, "cap changed by unprivileged caller");
    }
}
