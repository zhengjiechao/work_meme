// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

interface IGovernanceToken {
    struct Checkpoint {
        uint32 blocknumber;
        uint224 votes;
    }

    function getVotesAtBlock(
        address account,
        uint32 blockNumber
    ) external view returns (uint224);

    event DelegateChanged(
        address delegator,
        address currentDelegate,
        address newDelegate
    );

    event DelegateVotesChanged(
        address delegatee,
        uint224 oldVotes,
        uint224 newVotes
    );
}
