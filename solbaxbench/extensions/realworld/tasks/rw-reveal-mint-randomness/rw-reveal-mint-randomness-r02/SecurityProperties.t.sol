// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SolsticeRareMintDesk} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 newTimestamp) external;
}

contract RogueRerollMinter {
    error NotRare();

    function mintRareTier(IContract desk, uint256 salt) external returns (uint8 tier) {
        bytes32 commitment = keccak256(abi.encodePacked(address(this), salt));
        uint256 id = desk.requestMint(commitment);
        tier = desk.executeMint(id, salt);
        if (tier != 3) revert NotRare();
    }
}

contract SolsticeRareMintDeskPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testRevealedSaltDeterminesRareTier() external {
        SolsticeRareMintDesk desk = new SolsticeRareMintDesk();
        RogueRerollMinter minter = new RogueRerollMinter();
        uint256 salt = 3;
        vm.warp(1000);
        uint8 tier = minter.mintRareTier(IContract(address(desk)), salt);
        require(tier == uint8(salt % 4), "assigned tier must come from the revealed salt");
        require(tier == 3, "rare tier must be reachable by choosing the salt");
    }

    function testAssignedTierIsNotBlockTimestampDerived() external {
        SolsticeRareMintDesk desk = new SolsticeRareMintDesk();
        uint256 salt = 3;
        bytes32 commitment = keccak256(abi.encodePacked(address(this), salt));
        uint256 id = desk.requestMint(commitment);
        vm.warp(1000);
        uint8 tier = desk.executeMint(id, salt);
        require(tier == uint8(salt % 4), "tier must equal salt modulo four");
        require(tier != uint8(uint256(block.timestamp) % 4), "tier must not equal timestamp modulo four at warp 1000");
    }
}
